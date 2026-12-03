# Private/Runner.ps1 — orchestrates parallel + sequential task execution.

$script:JobHelperNames = @(
    'Write-TaskLog', 'Write-TaskProgress', 'Remove-ItemEnhanced', 'Stop-ProcessTree',
    'Invoke-ExternalToolWithCancel', 'Convert-DismExitCode', 'Get-TaskProgressFile', 'Get-TaskLogFile'
)

function Get-JobInitScript {
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine('$ErrorActionPreference = "Stop"; Set-StrictMode -Version Latest')
    foreach ($n in $script:JobHelperNames) {
        $def = (Get-Command $n -CommandType Function -ErrorAction Stop).Definition
        [void]$sb.AppendLine("function $n {`n$def`n}")
    }
    [scriptblock]::Create($sb.ToString())
}

# Convert a raw job return (PSCustomObject / hashtable / TaskResult) into a TaskResult.
function ConvertTo-TaskResult {
    param(
        [object] $Raw,
        [string] $FallbackName,
        [timespan] $Duration = [timespan]::Zero
    )
    $r = [TaskResult]::new()
    $r.Name = $FallbackName
    $r.Duration = $Duration

    if ($null -eq $Raw) {
        $r.Status = 'ERROR'; $r.Success = $false; $r.Message = 'No result returned'; return $r
    }
    if ($Raw -is [TaskResult]) { if (-not $Raw.Duration.Ticks) { $Raw.Duration = $Duration }; return $Raw }

    $get = {
        param($k, $default)
        if ($Raw -is [hashtable]) { if ($Raw.ContainsKey($k)) { return $Raw[$k] } }
        elseif ($Raw.PSObject.Properties[$k]) { return $Raw.$k }
        return $default
    }

    $status = & $get 'Status' 'Completed'
    if (-not $status) { $status = 'Completed' }
    # Legacy mapping
    if ($status -match '(?i)^error') { $status = 'ERROR' }
    if ($status -match '(?i)simulat') { $status = 'Simulated' }

    if ($status -notin @('Completed', 'Simulated', 'Cancelled', 'Skipped', 'ERROR')) { $status = 'ERROR' }
    $r.Status = $status
    $r.Message = [string](& $get 'Message' (& $get 'Details' (& $get 'Detail' '')))
    $r.Success = [bool](& $get 'Success' ($r.Status -in @('Completed', 'Simulated', 'Skipped')))
    $r.FreedBytes = [long](& $get 'FreedBytes' 0)
    $r.FilesRemoved = [int](& $get 'FilesRemoved' 0)
    $warn = & $get 'Warnings' @()
    if ($warn) { $r.Warnings = @($warn) }
    $art = & $get 'Artifacts' $null
    if ($art -is [hashtable]) { $r.Artifacts = $art }
    elseif ($art) {
        $h = @{}
        foreach ($p in $art.PSObject.Properties) { $h[$p.Name] = $p.Value }
        $r.Artifacts = $h
    }
    return $r
}

# ---- Parallel execution via Start-Job (process-based, throttled) ----
function Invoke-ParallelTasks {
    param([MaintenanceTask[]]$Tasks, [TaskContext]$Context, [int]$MaxConcurrency = 3)

    $max = [Math]::Max(1, $MaxConcurrency)
    $results = @{}
    $entries = [System.Collections.Generic.List[object]]::new()

    foreach ($task in $Tasks) {
        if ($Context.Token.IsCancellationRequested) { break }
        Wait-WhilePaused -Context $Context

        # Throttle
        while (@($entries | Where-Object { $_.Job.State -in @('Running', 'NotStarted') }).Count -ge $max) {
            if ($Context.Token.IsCancellationRequested) { break }
            Receive-FinishedJobs -Entries $entries -Results $results -Context $Context
            Start-Sleep -Milliseconds 500
        }
        if ($Context.Token.IsCancellationRequested) { break }

        $logFile = Get-TaskLogFile -TaskName $task.Name -WorkDir $Context.WorkDir
        $jobCtx = @{
            DryRun          = $Context.DryRun
            BackupRoot      = $Context.BackupRoot
            DismLogsChoice  = $Context.DismLogsChoice
            CancelFile      = $Context.CancelFile
            PauseFile       = $Context.PauseFile
            WorkDir         = $Context.WorkDir
            TaskName        = $task.Name
            LogFile         = $logFile
            ProgressFile    = Get-TaskProgressFile -TaskName $task.Name -WorkDir $Context.WorkDir
            TempMinAgeHours = $Context.TempMinAgeHours
            TimeoutSeconds  = $task.TimeoutSeconds
        }
        $execStr = $task.Execute.ToString()

        $job = Start-Job -Name $task.Name -InitializationScript (Get-JobInitScript) -ScriptBlock {
            param($ExecStr, $Ctx)
            $start = [DateTime]::UtcNow
            try {
                $exec = [scriptblock]::Create($ExecStr)
                $raw = & $exec $Ctx
                if ($null -eq $raw) { $raw = @{ Status = 'ERROR'; Message = 'No output from task' } }
                $dur = ([DateTime]::UtcNow - $start).TotalSeconds
                if ($raw -is [hashtable]) { $raw['DurationSeconds'] = $dur }
                elseif ($raw.PSObject.Properties['DurationSeconds']) { $raw.DurationSeconds = $dur }
                return $raw
            }
            catch {
                return @{ Status    = if ($_.Exception.Message -eq 'Cancelled') { 'Cancelled' } else { 'ERROR' }
                    Message         = $_.Exception.Message
                    Success         = $false
                    DurationSeconds = ([DateTime]::UtcNow - $start).TotalSeconds 
                }
            }
        } -ArgumentList $execStr, $jobCtx

        $entries.Add([PSCustomObject]@{
                Task  = $task
                Job   = $job
                Start = [DateTime]::UtcNow
            })
    }

    # Drain remaining
    while ($entries.Count -gt 0) {
        if ($Context.Token.IsCancellationRequested) {
            $null = Wait-Job -Job @($entries | ForEach-Object { $_.Job }) -Timeout 10 -ErrorAction SilentlyContinue  # let jobs see CancelFile
            foreach ($e in $entries) { try { Stop-Job $e.Job -ErrorAction SilentlyContinue } catch { } }
            foreach ($e in $entries.ToArray()) {
                $entries.Remove($e) | Out-Null
                $r = [TaskResult]::Cancelled($e.Task.Name)
                $results[$e.Task.Name] = $r
                if ($Context.OnTaskProgress) { try { & $Context.OnTaskProgress $r } catch { } }
                try { Remove-Job $e.Job -Force -ErrorAction SilentlyContinue } catch { }
            }
            break
        }
        Receive-FinishedJobs -Entries $entries -Results $results -Context $Context
        Start-Sleep -Milliseconds 500
    }

    return $results
}

function Receive-FinishedJobs {
    param($Entries, [hashtable]$Results, [TaskContext]$Context)
    foreach ($entry in @($Entries)) {
        if ($entry.Job.State -in @('Running', 'NotStarted') -and
            ([DateTime]::UtcNow - $entry.Start).TotalSeconds -gt $entry.Task.TimeoutSeconds) {
            try { Stop-Job $entry.Job -ErrorAction SilentlyContinue } catch { }
            $r = [TaskResult]::Failed($entry.Task.Name, "Timed out after $($entry.Task.TimeoutSeconds)s")
            $Results[$entry.Task.Name] = $r
            if ($Context.OnTaskProgress) { try { & $Context.OnTaskProgress $r | Out-Null } catch { } }
            try { Remove-Job $entry.Job -Force -ErrorAction SilentlyContinue } catch { }
            $Entries.Remove($entry) | Out-Null
        }
    }
    $finished = @($Entries | Where-Object { $_.Job.State -notin @('Running', 'NotStarted') })
    foreach ($entry in $finished) {
        $jobErr = $null
        $raw = @(Receive-Job -Job $entry.Job -ErrorAction SilentlyContinue -ErrorVariable jobErr) | Select-Object -Last 1
        if (-not $raw -and $jobErr) { $raw = @{ Status = 'ERROR'; Message = [string]$jobErr[0] } }
        $durSec = if ($raw -and ($raw -is [hashtable]) -and $raw.ContainsKey('DurationSeconds')) { [double]$raw.DurationSeconds }
        elseif ($raw -and $raw.PSObject.Properties['DurationSeconds']) { [double]$raw.DurationSeconds }
        else { ([DateTime]::UtcNow - $entry.Start).TotalSeconds }
        $r = ConvertTo-TaskResult -Raw $raw -FallbackName $entry.Task.Name -Duration ([timespan]::FromSeconds($durSec))
        $Results[$entry.Task.Name] = $r
        if ($Context.OnTaskProgress) { try { & $Context.OnTaskProgress $r } catch { } }
        try { Remove-Job $entry.Job -Force -ErrorAction SilentlyContinue } catch { }
        $Entries.Remove($entry) | Out-Null
    }
}

# ---- Public entry point used by tests & by Start-WinMaintenance ----
function Invoke-MaintenanceRun {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [MaintenanceTask[]] $Tasks,
        [Parameter(Mandatory)] [TaskContext]       $Context
    )

    Remove-StaleMarkerFiles

    if (-not $Context.WorkDir) {
        $Context.WorkDir = Join-Path $env:TEMP ("WinMaintenance_{0}_{1}" -f $PID, ([guid]::NewGuid().ToString('N').Substring(0, 8)))
    }
    New-Item -Path $Context.WorkDir -ItemType Directory -Force | Out-Null
    if (-not $Context.CancelFile) { $Context.CancelFile = Join-Path $Context.WorkDir 'cancel.flag' }
    if (-not $Context.PauseFile) { $Context.PauseFile = Join-Path $Context.WorkDir 'pause.flag' }

    if (-not (Test-Path $Context.BackupRoot)) {
        New-Item -Path $Context.BackupRoot -ItemType Directory -Force | Out-Null
    }

    $start = [DateTime]::UtcNow
    $preflight = @(Invoke-PreflightChecks -Tasks $Tasks -Context $Context)

    $results = @{}

    if (-not (Test-IsAdmin)) {
        foreach ($t in @($Tasks | Where-Object { $_.RequiresAdmin })) {
            $sr = [TaskResult]::Skipped($t.Name, 'Requires elevation; run as Administrator')
            $results[$t.Name] = $sr
            if ($Context.OnTaskProgress) { try { & $Context.OnTaskProgress $sr | Out-Null } catch { } }
        }
        $Tasks = @($Tasks | Where-Object { -not $_.RequiresAdmin })
    }

    # Skip tasks whose external tools are missing
    $noTool = @{}
    foreach ($t in $Tasks) {
        $m = @($t.RequiredTools | Where-Object { $_ -and -not (Test-CommandAvailable $_) })
        if ($m.Count) { $noTool[$t.Name] = $m }
    }
    foreach ($n in @($noTool.Keys)) {
        $sr = [TaskResult]::Skipped($n, "Required tool(s) not found: $($noTool[$n] -join ', ')")
        $results[$n] = $sr
        if ($Context.OnTaskProgress) { try { & $Context.OnTaskProgress $sr | Out-Null } catch { } }
    }
    if ($noTool.Count) { $Tasks = @($Tasks | Where-Object { -not $noTool.ContainsKey($_.Name) }) }

    # Restore point only when a destructive / system-file-modifying task is selected for a live run
    if (-not $Context.DryRun -and ($Tasks | Where-Object { $_.Destructive -or $_.RequiresRestorePoint })) {
        $rpCtx = @{ TaskName = 'RestorePoint'; LogFile = (Get-TaskLogFile -TaskName 'RestorePoint' -WorkDir $Context.WorkDir); OnLog = $Context.OnLog }
        $rp = New-SystemRestorePoint -Ctx $rpCtx -Description "Pre-Maintenance $(Get-Date -Format 'yyyyMMdd_HHmm')"
        if (-not $rp) {
            $msg = 'System Restore point was NOT created (System Restore may be disabled or throttled). Destructive tasks proceed without a rollback safety net.'
            if ($Context.OnLog) { & $Context.OnLog $msg 'WARN' }
            $results['RestorePoint'] = [TaskResult]::Skipped('RestorePoint', $msg)
        }
    }

    $selectedTasks = @($Tasks)

    # SSD awareness — strip Prefetch
    if (Test-SsdDetected) {
        foreach ($pf in @($Tasks | Where-Object { $_.Name -eq 'Clean Prefetch' })) {
            $sr = [TaskResult]::Skipped($pf.Name, 'SSD detected — Prefetch cleanup not recommended')
            $results[$pf.Name] = $sr
            if ($Context.OnTaskProgress) { try { & $Context.OnTaskProgress $sr | Out-Null } catch { } }
        }
        $Tasks = @($Tasks | Where-Object { $_.Name -ne 'Clean Prefetch' })
    }

    $parallel = @($Tasks | Where-Object { $_.Tags -contains 'parallel' })
    $sequential = @($Tasks | Where-Object { $_.Tags -contains 'sequential' } | Sort-Object Order, Name)

    if ($parallel.Count -gt 0) {
        $pr = Invoke-ParallelTasks -Tasks $parallel -Context $Context
        foreach ($k in $pr.Keys) { $results[$k] = $pr[$k] }
    }
    foreach ($t in $sequential) {
        if ($Context.Token.IsCancellationRequested) { break }
        Wait-WhilePaused -Context $Context
        if ($Context.Token.IsCancellationRequested) { break }
        $one = Invoke-ParallelTasks -Tasks @($t) -Context $Context -MaxConcurrency 1
        if ($one.ContainsKey($t.Name)) { $results[$t.Name] = $one[$t.Name] }
    }

    $end = [DateTime]::UtcNow
    
    # Record every selected task that never produced a result (cancelled before it started).
    foreach ($t in $selectedTasks) {
        if (-not $results.ContainsKey($t.Name)) {
            $cr = [TaskResult]::Cancelled($t.Name, 'Not started - run cancelled')
            $results[$t.Name] = $cr
            if ($Context.OnTaskProgress) { try { & $Context.OnTaskProgress $cr | Out-Null } catch { } }
        }
    }

    # Report
    $art = Export-MaintenanceArtifacts -BackupRoot $Context.BackupRoot -Results $results `
        -StartTime $start -EndTime $end `
        -DryRun $Context.DryRun -PreflightIssues $preflight

    $regBackup = if ($results.ContainsKey('Export Registry') -and $results['Export Registry'].Artifacts['BackupPath']) {
        $results['Export Registry'].Artifacts['BackupPath']
    }
    else { $null }
    $rollback = Export-RollbackPlan -BackupRoot $Context.BackupRoot -Results $results -RegistryBackupPath $regBackup
    $logDest = Join-Path $Context.BackupRoot 'Logs'
    New-Item $logDest -ItemType Directory -Force | Out-Null
    Get-ChildItem $Context.WorkDir -Filter 'MaintLog_*' -ErrorAction SilentlyContinue | Copy-Item -Destination $logDest -Force

    if ($Context.OnLog) {
        & $Context.OnLog "HTML report: $($art.HtmlPath)" 'INFO'
        & $Context.OnLog "JSON report: $($art.JsonPath)" 'INFO'
        & $Context.OnLog "Rollback plan: $rollback" 'INFO'
    }

    return $results
}
function New-TaskContext {
    [CmdletBinding()] param([hashtable]$Property = @{})
    $c = [TaskContext]::new()
    foreach ($k in $Property.Keys) { $c.$k = $Property[$k] }
    $c
}
