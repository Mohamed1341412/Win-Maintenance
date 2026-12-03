# Private/Helpers.ps1 — shared, non-task helpers.

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $pr = [Security.Principal.WindowsPrincipal]::new($id)
    $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-CommandAvailable {
    param([string]$Name)
    [bool](Get-Command -Name $Name -ErrorAction SilentlyContinue)
}

function ConvertTo-HtmlSafe {
    param([string]$s)
    if ([string]::IsNullOrEmpty($s)) { return '' }
    $s.Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;').Replace('"', '&quot;')
}

function Get-TaskLogFile {
    param([string]$TaskName, [string]$WorkDir)
    $safe = ($TaskName -replace '[^a-zA-Z0-9\-_]', '_')
    $dir = if ($WorkDir) { $WorkDir } else { $env:TEMP }
    Join-Path $dir ("MaintLog_{0}.txt" -f $safe)
}

function Get-TaskProgressFile {
    param([string]$TaskName, [string]$WorkDir)
    $safe = ($TaskName -replace '[^a-zA-Z0-9\-_]', '_')
    $dir = if ($WorkDir) { $WorkDir } else { $env:TEMP }
    Join-Path $dir ("MaintProg_{0}.txt" -f $safe)
}

function Convert-DismExitCode {
    param([int]$ExitCode)
    switch ($ExitCode) {
        0 { return @{ Success = $true; Reboot = $false; Message = 'Completed successfully' } }
        3010 { return @{ Success = $true; Reboot = $true; Message = 'Completed - reboot required' } }
        1641 { return @{ Success = $true; Reboot = $true; Message = 'Completed - reboot initiated' } }
        87 { return @{ Success = $false; Reboot = $false; Message = 'Invalid parameter (87)' } }
        50 { return @{ Success = $false; Reboot = $false; Message = 'Not supported on this edition (50)' } }
        -2146498529 { return @{ Success = $false; Reboot = $false; Message = 'Source files not found (0x800f081f)' } }
        -2147024891 { return @{ Success = $false; Reboot = $false; Message = 'Access denied (0x80070005)' } }
        -2147024894 { return @{ Success = $false; Reboot = $false; Message = 'File not found (0x80070002)' } }
        default { return @{ Success = $false; Reboot = $false; Message = ("DISM exit {0} (0x{1:X8})" -f $ExitCode, $ExitCode) } }
    }
}

function Remove-StaleMarkerFiles {
    foreach ($f in @((Join-Path $env:TEMP 'MaintenanceCancel.flag'), (Join-Path $env:TEMP 'MaintenancePause.flag'))) {
        if (Test-Path $f) { Remove-Item $f -Force -ErrorAction SilentlyContinue }
    }
    Get-ChildItem $env:TEMP -Filter 'MaintLog_*.txt'  -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    Get-ChildItem $env:TEMP -Filter 'MaintProg_*.txt' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    Get-ChildItem $env:TEMP -Directory -Filter 'WinMaintenance_*' -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -lt (Get-Date).AddHours(-24) } |
    ForEach-Object { Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
}

# In-process equivalent of the job-scope helper: called by sequential tasks.
# Also writes to the per-task log file for report reproducibility.
function Write-TaskLog {
    param(
        [Parameter(Mandatory)] [hashtable] $Ctx,
        [Parameter(Mandatory)] [string]    $Message,
        [ValidateSet('INFO', 'WARN', 'ERROR', 'DEBUG')] [string] $Level = 'INFO'
    )
    $line = "{0} [{1}] {2}" -f ([DateTime]::UtcNow.ToString('o')), $Level, $Message
    try { $line | Out-File -FilePath $Ctx.LogFile -Append -Encoding UTF8 -ErrorAction SilentlyContinue } catch { }
    if ($Ctx.ContainsKey('OnLog') -and $Ctx.OnLog) {
        try { & $Ctx.OnLog $Message $Level } catch { }
    }
}

function Write-TaskProgress {
    param(
        [Parameter(Mandatory)] [hashtable] $Ctx,
        [Parameter(Mandatory)] [int]       $Percent,
        [string] $Detail = ''
    )
    $pf = if ($Ctx.ContainsKey('ProgressFile') -and $Ctx.ProgressFile) { $Ctx.ProgressFile }
    else { Get-TaskProgressFile -TaskName $Ctx.TaskName -WorkDir $Ctx.WorkDir }
    try {
        "$([DateTime]::UtcNow.ToString('o'))|$Percent|$Detail" |
        Out-File -FilePath $pf -Encoding ASCII -Append -ErrorAction SilentlyContinue
    }
    catch { }
}

function Wait-WhilePaused {
    param([TaskContext]$Context)
    while ($Context.PauseFile -and (Test-Path $Context.PauseFile)) {
        if ($Context.Token.IsCancellationRequested) { return }
        Start-Sleep -Milliseconds 300
    }
}

# Better than Remove-Item for locked system files.
function Remove-ItemEnhanced {
    param([string]$Path)
    if (-not (Test-Path $Path)) { return }
    try {
        Remove-Item -Path $Path -Recurse -Force -ErrorAction Stop
    }
    catch {
        try {
            if (Test-Path $Path -PathType Container) { [System.IO.Directory]::Delete($Path, $true) }
            else { [System.IO.File]::Delete($Path) }
        }
        catch { }
    }
}

function Stop-ProcessTree {
    param([System.Diagnostics.Process]$Process)
    if (-not $Process) { return }
    try { if (-not $Process.HasExited) { & taskkill.exe /PID $Process.Id /T /F 2>$null | Out-Null } } catch { }
    try { if (-not $Process.HasExited) { $Process.Kill() } } catch { }
}

# Runs an external tool, polls cancel file & timeout. Returns the exit code.
# Copied into jobs by Get-JobInitScript (see $script:JobHelperNames in Runner.ps1).
function Invoke-ExternalToolWithCancel {
    param(
        [Parameter(Mandatory)] [string] $FilePath,
        [string[]] $Arguments = @(),
        [string]   $CancelFile,
        [int]      $TimeoutSeconds = 0,
        [string]   $LogFile
    )
    $quoted = @($Arguments | ForEach-Object { if ($_ -match '\s' -and $_ -notmatch '^".*"$') { '"{0}"' -f $_ } else { $_ } })
    $sp = @{ FilePath = $FilePath; PassThru = $true; NoNewWindow = $true }
    if ($quoted.Count -gt 0) { $sp.ArgumentList = $quoted }
    $outFile = $null; $errFile = $null
    if ($LogFile) {
        $outFile = "$LogFile.stdout"; $errFile = "$LogFile.stderr"
        $sp.RedirectStandardOutput = $outFile
        $sp.RedirectStandardError = $errFile
    }
    $p = Start-Process @sp
    $null = $p.Handle   # cache the process handle so ExitCode stays readable after exit
    $deadline = if ($TimeoutSeconds -gt 0) { [DateTime]::UtcNow.AddSeconds([Math]::Max(1, $TimeoutSeconds - 5)) } else { [DateTime]::MaxValue }
    try {
        while (-not $p.HasExited) {
            if ([DateTime]::UtcNow -gt $deadline) { Stop-ProcessTree -Process $p; throw "Timeout after ${TimeoutSeconds}s" }
            if ($CancelFile -and (Test-Path $CancelFile)) { Stop-ProcessTree -Process $p; throw 'Cancelled' }
            Start-Sleep -Milliseconds 500
        }
        $p.WaitForExit()
    }
    finally {
        if ($LogFile) {
            foreach ($pair in @(@{ File = $outFile; Tag = 'stdout' }, @{ File = $errFile; Tag = 'stderr' })) {
                $f = $pair.File
                if ($f -and (Test-Path $f)) {
                    try {
                        $bytes = [System.IO.File]::ReadAllBytes($f)
                        if ($bytes.Length) {
                            $enc = if (($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) -or [Array]::IndexOf($bytes, [byte]0) -ge 0) { [System.Text.Encoding]::Unicode } else { [System.Text.Encoding]::UTF8 }
                            $text = $enc.GetString($bytes).TrimEnd()
                            if ($text) { "--- $FilePath $($pair.Tag) ---`n$text" | Out-File -FilePath $LogFile -Append -Encoding UTF8 -ErrorAction SilentlyContinue }
                        }
                    }
                    catch { }
                    Remove-Item $f -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }
    $p.Refresh()
    $code = $p.ExitCode
    if ($null -eq $code) { throw "Could not read the exit code of $FilePath (process finished, handle lost)." }
    return [int]$code
}

# Returns a human-readable reason why a restore point can't be created, or $null if it looks possible.
function Get-RestorePointBlocker {
    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        if ($os.ProductType -ne 1) { return 'non-workstation OS' }
    }
    catch { }
    $srKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
    try {
        if ((Get-ItemProperty -Path $srKey -Name DisableSR -ErrorAction SilentlyContinue).DisableSR -eq 1) { return 'System Restore is disabled by policy' }
    }
    catch { }
    try {
        if (Test-CommandAvailable 'Get-ComputerRestorePoint') {
            $freq = 1440
            $v = Get-ItemProperty -Path $srKey -Name SystemRestorePointCreationFrequency -ErrorAction SilentlyContinue
            if ($v) { $freq = [int]$v.SystemRestorePointCreationFrequency }
            $last = Get-ComputerRestorePoint -ErrorAction Stop | Sort-Object SequenceNumber -Descending | Select-Object -First 1
            if ($last -and $freq -gt 0) {
                $when = [Management.ManagementDateTimeConverter]::ToDateTime($last.CreationTime)
                if (((Get-Date) - $when).TotalMinutes -lt $freq) { return "a restore point was already created at $when (Windows throttles to one per $freq min)" }
            }
        }
    }
    catch { }
    return $null
}

# Restore point — returns $true/$false, logs via ctx.
function New-SystemRestorePoint {
    param([hashtable] $Ctx, [string]$Description)
    $blocker = Get-RestorePointBlocker
    if ($blocker) { Write-TaskLog $Ctx "No restore point: $blocker" 'WARN'; return $false }
    try {
        if (Test-CommandAvailable 'Checkpoint-Computer') {
            # -WarningAction Stop: the 24h throttle is only a warning, which would otherwise look like success
            Checkpoint-Computer -Description $Description -RestorePointType MODIFY_SETTINGS -ErrorAction Stop -WarningAction Stop
        }
        else {
            $ps51 = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'
            if (-not (Test-Path $ps51)) { throw 'Windows PowerShell 5.1 not found for the Checkpoint-Computer fallback' }
            $desc = $Description -replace "'", "''"
            $out = & $ps51 -NoProfile -NonInteractive -Command "Checkpoint-Computer -Description '$desc' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop -WarningAction Stop" 2>&1
            if ($LASTEXITCODE -ne 0) { throw (($out | Out-String).Trim()) }
        }
        Write-TaskLog $Ctx "System restore point created: $Description"
        return $true
    }
    catch {
        Write-TaskLog $Ctx "Restore point failed: $($_.Exception.Message)" 'WARN'
        return $false
    }
}
