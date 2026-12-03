# Tasks/SystemTasks.ps1 — the 11 built-in tasks. Fully cancellable, dry-run aware,
# returning the standard shape {Status, Message, FreedBytes, FilesRemoved, Warnings, Artifacts}.

# ---------- Export Registry ----------
Register-MaintenanceTask -Name 'Export Registry' -Description 'Backup HKLM\SOFTWARE' `
    -Weight 5 -TimeoutSeconds 300 -RequiredFreeGB 1 -Tags @('parallel') -RequiredTools @('reg.exe') -Execute {
    param($ctx)
    if ($ctx.DryRun) {
        return @{ Status = 'Simulated'; Message = "Would export HKLM\SOFTWARE to $($ctx.BackupRoot)\RegistryBackup.reg" }
    }
    $out = Join-Path $ctx.BackupRoot 'RegistryBackup.reg'
    $exit = Invoke-ExternalToolWithCancel -FilePath 'reg.exe' `
        -Arguments @('export', 'HKLM\SOFTWARE', $out, '/y') `
        -CancelFile $ctx.CancelFile -TimeoutSeconds $ctx.TimeoutSeconds -LogFile $ctx.LogFile
    if ($exit -ne 0) { throw "reg.exe export failed (exit $exit)" }
    $size = (Get-Item $out).Length
    return @{
        Status = 'Completed'; Message = "Registry exported ($([Math]::Round($size/1MB,2)) MB)"
        Artifacts = @{ BackupPath = $out; RollbackHint = ('reg import "{0}"' -f $out) }
    }
}

# ---------- Clean Temporary Files ----------
Register-MaintenanceTask -Name 'Clean Temporary Files' -Description 'Remove %TEMP% contents' `
    -RequiresAdmin $false -Weight 15 -TimeoutSeconds 600 -Tags @('parallel') -Execute {
    param($ctx)
    if ($ctx.DryRun) { return @{ Status = 'Simulated'; Message = "Would clean $env:TEMP" } }
    Write-TaskLog $ctx "Cleaning $env:TEMP"
    $count = 0; $freed = 0
    $minAge = 0; if ($ctx.ContainsKey('TempMinAgeHours')) { $minAge = [int]$ctx.TempMinAgeHours }
    $cutoff = if ($minAge -gt 0) { (Get-Date).AddHours(-$minAge) } else { $null }
    $items = @(Get-ChildItem -Path $env:TEMP -Force -ErrorAction SilentlyContinue)
    $total = [Math]::Max(1, $items.Count); $i = 0
    foreach ($item in $items) {
        if ($ctx.CancelFile -and (Test-Path $ctx.CancelFile)) { throw 'Cancelled' }
        if ($ctx.WorkDir -and $item.FullName -eq $ctx.WorkDir) { continue }
        if ($ctx.BackupRoot) {
            $br = [IO.Path]::GetFullPath($ctx.BackupRoot).TrimEnd('\')
            $it = [IO.Path]::GetFullPath($item.FullName).TrimEnd('\')
            if ($it.Equals($br, [StringComparison]::OrdinalIgnoreCase) -or
                $br.StartsWith($it + '\', [StringComparison]::OrdinalIgnoreCase) -or
                $it.StartsWith($br + '\', [StringComparison]::OrdinalIgnoreCase)) { continue }
        }
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
        if ($cutoff -and $item.LastWriteTime -gt $cutoff) { continue }
        if ($item.Name -like 'MaintLog_*' -or $item.Name -like 'MaintProg_*' -or
            $item.Name -in @('MaintenanceCancel.flag', 'MaintenancePause.flag')) { continue }
        $sz = 0
        if ($item.PSIsContainer) {
            foreach ($f in @(Get-ChildItem $item.FullName -Recurse -Force -File -ErrorAction SilentlyContinue)) { $sz += $f.Length }
        }
        else { $sz = $item.Length }
        Remove-ItemEnhanced $item.FullName
        if (-not (Test-Path -LiteralPath $item.FullName)) { $count++; $freed += $sz }
        $i++
        if ($i % 25 -eq 0) { Write-TaskProgress $ctx ([int](100 * $i / $total)) "$i / $total" }
    }
    Write-TaskProgress $ctx 100 "$count items processed"
    return @{ Status = 'Completed'; Message = "$count items removed from TEMP"
        FreedBytes = $freed; FilesRemoved = $count 
    }
}

# ---------- Clean Recycle Bin ----------
Register-MaintenanceTask -Name 'Clean Recycle Bin' -Description 'Empty all recycle bins' `
    -Weight 10 -TimeoutSeconds 300 -Tags @('parallel') -Execute {
    param($ctx)
    if ($ctx.DryRun) { return @{ Status = 'Simulated'; Message = 'Would empty recycle bins' } }
    $before = 0
    try {
        Get-ChildItem "$env:SystemDrive\`$Recycle.Bin" -Force -Recurse -ErrorAction SilentlyContinue |
        ForEach-Object { $before += if ($_.PSIsContainer) { 0 } else { $_.Length } }
    }
    catch { }
    Clear-RecycleBin -Force -ErrorAction SilentlyContinue
    return @{ Status = 'Completed'; Message = 'Recycle bin emptied'; FreedBytes = $before }
}

# ---------- Clean Prefetch ----------
Register-MaintenanceTask -Name 'Clean Prefetch' -Description 'Clear Prefetch cache (skipped on SSD)' `
    -Weight 5 -TimeoutSeconds 120 -Tags @('parallel') -Execute {
    param($ctx)
    if ($ctx.DryRun) { return @{ Status = 'Simulated'; Message = 'Would clear C:\Windows\Prefetch' } }
    $path = Join-Path $env:windir 'Prefetch'
    if (-not (Test-Path $path)) { return @{ Status = 'Skipped'; Message = 'Prefetch directory not present' } }
    $count = 0; $freed = 0
    $items = @(Get-ChildItem $path -Force -ErrorAction SilentlyContinue)
    $total = [Math]::Max(1, $items.Count); $i = 0
    foreach ($item in $items) {
        if ($ctx.CancelFile -and (Test-Path $ctx.CancelFile)) { throw 'Cancelled' }
        $sz = 0
        if ($item.PSIsContainer) {
            foreach ($f in @(Get-ChildItem $item.FullName -Recurse -Force -File -ErrorAction SilentlyContinue)) { $sz += $f.Length }
        }
        else { $sz = $item.Length }
        Remove-ItemEnhanced $item.FullName
        if (-not (Test-Path -LiteralPath $item.FullName)) { $count++; $freed += $sz }
        $i++
        if ($i % 25 -eq 0) { Write-TaskProgress $ctx ([int](100 * $i / $total)) "$i / $total" }
    }
    return @{ Status = 'Completed'; Message = "$count prefetch files removed"; FilesRemoved = $count; FreedBytes = $freed }
}

# ---------- Stop/Start System Services ----------
Register-MaintenanceTask -Name 'Stop/Start System Services' -Description 'Restart key Windows services' `
    -RequiresAdmin $true -Weight 10 -TimeoutSeconds 300 -Order 10 -Tags @('sequential') -Execute {
    param($ctx)
    if ($ctx.DryRun) { return @{ Status = 'Simulated'; Message = 'Would restart wuauserv, bits, cryptsvc, DoSvc (and their running dependents)' } }
    if (Get-Process -Name 'TrustedInstaller', 'TiWorker' -ErrorAction SilentlyContinue) {
        return @{ Status = 'Skipped'; Message = 'Windows servicing (TrustedInstaller/TiWorker) is running - not restarting update services' }
    }
    $snapshot = @{}
    $restarted = 0
    foreach ($s in @('wuauserv', 'bits', 'cryptsvc', 'DoSvc')) {
        try {
            $svc = Get-Service $s -ErrorAction Stop
            $snapshot[$s] = $svc.Status.ToString()
            if ($svc.Status -ne 'Running') { Write-TaskLog $ctx "$s was $($svc.Status); left unchanged"; continue }
            $deps = @(Get-Service $s -DependentServices -ErrorAction SilentlyContinue | Where-Object Status -eq 'Running')
            Stop-Service $s -Force -ErrorAction Stop
            Write-TaskLog $ctx "Stopped $s"
            Start-Service $s -ErrorAction Stop
            Write-TaskLog $ctx "Restarted $s"
            foreach ($d in $deps) {
                try { Start-Service $d.Name -ErrorAction Stop; Write-TaskLog $ctx "Restarted dependent $($d.Name)" }
                catch { Write-TaskLog $ctx "Dependent $($d.Name) did not restart: $($_.Exception.Message)" 'WARN' }
            }
            $restarted++
        }
        catch { Write-TaskLog $ctx "Service $s : $($_.Exception.Message)" 'WARN' }
    }
    return @{ Status = 'Completed'; Message = "$restarted service(s) restarted"
        Artifacts = @{ ServiceStateSnapshot = $snapshot } 
    }
}

# ---------- Run SFC ----------
Register-MaintenanceTask -Name 'Run SFC' -Description 'System File Checker /scannow' `
    -Weight 25 -TimeoutSeconds 1200 -Order 30 -RequiredFreeGB 2 -RequiresRestorePoint $true -Tags @('sequential') -RequiredTools @('sfc.exe') -Execute {
    param($ctx)
    if ($ctx.DryRun) { return @{ Status = 'Simulated'; Message = 'Would run sfc /scannow' } }
    Write-TaskLog $ctx 'Starting SFC (this can take 20+ minutes)'
    $exit = Invoke-ExternalToolWithCancel -FilePath 'sfc.exe' -Arguments @('/scannow') `
        -CancelFile $ctx.CancelFile -TimeoutSeconds $ctx.TimeoutSeconds -LogFile $ctx.LogFile
    $warn = @()
    $cbs = Join-Path $env:windir 'Logs\CBS\CBS.log'
    if (Test-Path $cbs) {
        try {
            if (Get-Content $cbs -Tail 5000 | Select-String -Pattern '\[SR\].*(Cannot repair|corrupt)' -ErrorAction SilentlyContinue | Select-Object -First 1) {
                $warn += 'CBS.log has repair/corruption entries - review it (SFC exit 0 does not guarantee zero violations)'
            }
        }
        catch { }
    }
    return @{ Status = 'Completed'; Message = "SFC finished (exit $exit)"; Warnings = $warn }
}

# ---------- DISM Cleanup ----------
Register-MaintenanceTask -Name 'DISM Cleanup' -Description 'DISM /Online /Cleanup-Image /RestoreHealth' `
    -Weight 35 -TimeoutSeconds 1800 -Order 20 -RequiredFreeGB 5 -RequiresRestorePoint $true -Tags @('sequential') -RequiredTools @('dism.exe') -Execute {
    param($ctx)
    if ($ctx.DryRun) { return @{ Status = 'Simulated'; Message = 'Would run DISM /RestoreHealth' } }
    Write-TaskLog $ctx 'Starting DISM RestoreHealth (30+ minutes)'
    $exit = Invoke-ExternalToolWithCancel -FilePath 'dism.exe' `
        -Arguments @('/Online', '/Cleanup-Image', '/RestoreHealth', '/Quiet') `
        -CancelFile $ctx.CancelFile -TimeoutSeconds $ctx.TimeoutSeconds -LogFile $ctx.LogFile
    $d = Convert-DismExitCode -ExitCode $exit
    if (-not $d.Success) { throw "DISM: $($d.Message)" }
    $warn = @(); if ($d.Reboot) { $warn += 'Reboot required' }
    return @{ Status = 'Completed'; Message = "DISM: $($d.Message)"; Warnings = $warn }
}

# ---------- Clean WinSxS Components ----------
Register-MaintenanceTask -Name 'Clean WinSxS Components' -Description 'DISM component cleanup (destructive)' `
    -Destructive $true -DefaultEnabled $false -Weight 30 -TimeoutSeconds 2400 -Order 40 -RequiredFreeGB 5 -RequiredTools @('dism.exe') `
    -Tags @('sequential') -Execute {
    param($ctx)
    if ($ctx.DryRun) { return @{ Status = 'Simulated'; Message = 'Would run DISM /StartComponentCleanup /ResetBase' } }
    Write-TaskLog $ctx 'Starting WinSxS cleanup'
    $exit = Invoke-ExternalToolWithCancel -FilePath 'dism.exe' `
        -Arguments @('/Online', '/Cleanup-Image', '/StartComponentCleanup', '/ResetBase') `
        -CancelFile $ctx.CancelFile -TimeoutSeconds $ctx.TimeoutSeconds -LogFile $ctx.LogFile
    $d = Convert-DismExitCode -ExitCode $exit
    if (-not $d.Success) { throw "WinSxS: $($d.Message)" }
    $warn = @(); if ($d.Reboot) { $warn += 'Reboot required' }
    return @{ Status = 'Completed'; Message = "WinSxS: $($d.Message)"; Warnings = $warn
        Artifacts = @{ RollbackHint = '# WinSxS cleanup is not reversible. Windows Update re-populates components on next check.' } 
    }
}

# ---------- Manage DISM Logs ----------
Register-MaintenanceTask -Name 'Manage DISM Logs' -Description 'Archive or delete DISM logs per user choice' `
    -DefaultEnabled $false -Weight 5 -TimeoutSeconds 60 -Tags @('parallel') -Execute {
    param($ctx)
    $choice = if ($ctx.DismLogsChoice) { $ctx.DismLogsChoice } else { 'Skip' }
    if ($choice -eq 'Skip') { return @{ Status = 'Skipped'; Message = 'User chose Skip' } }
    if ($ctx.DryRun) { return @{ Status = 'Simulated'; Message = "Would $($choice.ToLower()) DISM logs" } }
    $logs = @("$env:windir\Logs\DISM", "$env:windir\Logs\CBS")
    if ($choice -eq 'Archive') {
        $dest = Join-Path $ctx.BackupRoot 'DismLogs'
        New-Item -Path $dest -ItemType Directory -Force | Out-Null
        foreach ($l in $logs) { if (Test-Path $l) { Copy-Item "$l\*" $dest -Recurse -Force -ErrorAction SilentlyContinue } }
        return @{ Status = 'Completed'; Message = "Archived to $dest" }
    }
    if ($choice -eq 'Delete') {
        $dest = Join-Path $ctx.BackupRoot 'DismLogs_BeforeDelete'
        $removed = 0
        foreach ($l in $logs) {
            if (-not (Test-Path $l)) { continue }
            $sub = Join-Path $dest (Split-Path $l -Leaf)
            New-Item $sub -ItemType Directory -Force | Out-Null
            foreach ($f in @(Get-ChildItem $l -File -ErrorAction SilentlyContinue)) {
                try {
                    Copy-Item $f.FullName $sub -Force -ErrorAction Stop
                    Remove-Item $f.FullName -Force -ErrorAction Stop
                    $removed++
                }
                catch { Write-TaskLog $ctx "Kept $($f.Name): $($_.Exception.Message)" 'WARN' }
            }
        }
        return @{ Status = 'Completed'; Message = "$removed log file(s) archived to $dest, then deleted"; FilesRemoved = $removed
            Artifacts = @{ BackupPath = $dest; RollbackHint = "# Deleted logs were archived to: $dest" } 
        }
    }
    return @{ Status = 'Skipped'; Message = "Unknown choice: $choice" }
}

# ---------- Reset System Permissions ----------
Register-MaintenanceTask -Name 'Reset System Permissions' -Description 'icacls reset on %windir% (saves ACLs first)' `
    -Destructive $true -DefaultEnabled $false -Weight 10 -TimeoutSeconds 1800 -Order 50 -RequiredFreeGB 1 `
    -Tags @('sequential') -RequiredTools @('icacls.exe') -Execute {
    param($ctx)
    if ($ctx.DryRun) { return @{ Status = 'Simulated'; Message = "Would save ACLs of $env:windir, then reset them" } }
    $acl = Join-Path $ctx.BackupRoot 'WindowsAcl.bak'
    $half = [int]($ctx.TimeoutSeconds / 2)
    Write-TaskLog $ctx "Saving ACLs of $env:windir to $acl"
    $exit = Invoke-ExternalToolWithCancel -FilePath 'icacls.exe' `
        -Arguments @("$env:windir\*", '/save', $acl, '/t', '/c', '/q') `
        -CancelFile $ctx.CancelFile -TimeoutSeconds $half -LogFile $ctx.LogFile
    if (-not (Test-Path $acl)) { throw "ACL backup failed (icacls exit $exit); permissions were NOT reset." }
    Write-TaskLog $ctx "Resetting ACLs on $env:windir"
    $exit = Invoke-ExternalToolWithCancel -FilePath 'icacls.exe' `
        -Arguments @($env:windir, '/reset', '/t', '/c', '/q') `
        -CancelFile $ctx.CancelFile -TimeoutSeconds $half -LogFile $ctx.LogFile
    if ($exit -ne 0) { Write-TaskLog $ctx "icacls /reset returned $exit" 'WARN' }
    return @{ Status = 'Completed'; Message = 'System permissions reset (ACL backup saved)'
        Artifacts = @{ BackupPath = $acl; RollbackHint = ('icacls "{0}" /restore "{1}" /c /q' -f $env:windir, $acl) } 
    }
}

# ---------- Schedule CHKDSK on Restart ----------
Register-MaintenanceTask -Name 'Schedule CHKDSK on Restart' -Description 'Schedule boot-time disk check' `
    -DefaultEnabled $false -Weight 5 -TimeoutSeconds 60 -Tags @('parallel') -RequiredTools @('chkntfs.exe') -Execute {
    param($ctx)
    if ($ctx.DryRun) { return @{ Status = 'Simulated'; Message = 'Would schedule CHKDSK on C:' } }
    $exit = Invoke-ExternalToolWithCancel -FilePath 'chkntfs.exe' -Arguments @('/c', $env:SystemDrive) `
        -CancelFile $ctx.CancelFile -TimeoutSeconds $ctx.TimeoutSeconds -LogFile $ctx.LogFile
    if ($exit -ne 0) { throw "chkntfs exited $exit" }
    return @{ Status = 'Completed'; Message = 'CHKDSK scheduled for next restart'
        Artifacts = @{ RollbackHint = '# Cancel with: chkntfs /x C:' } 
    }
}
