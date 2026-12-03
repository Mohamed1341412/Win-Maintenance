# Private/Preflight.ps1 — verify the environment before starting.
$script:SsdCache = $null

function Invoke-PreflightChecks {
    param(
        [MaintenanceTask[]] $Tasks,
        [TaskContext]       $Context
    )
    $issues = [System.Collections.Generic.List[string]]::new()

    # 1. Admin
    if ($Tasks | Where-Object { $_.RequiresAdmin }) {
        if (-not (Test-IsAdmin)) {
            $issues.Add('Administrator privileges are required by at least one selected task.')
        }
    }

    # 2. Required external tools per task (declared on the task itself)
    foreach ($t in $Tasks) {
        foreach ($tool in $t.RequiredTools) {
            if (-not (Test-CommandAvailable $tool)) {
                $issues.Add("Task '$($t.Name)' requires '$tool' which is not on PATH.")
            }
        }
    }

    # 3. Free space per destructive task
    try {
        $drive = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'" -ErrorAction Stop
        if ($drive) {
            $freeGB = [double]$drive.FreeSpace / 1GB
            $needGB = [double](($Tasks | Measure-Object -Property RequiredFreeGB -Maximum).Maximum)
            if ($freeGB -lt $needGB) {
                $issues.Add("System drive has $([Math]::Round($freeGB,2)) GB free; selected tasks may need up to $needGB GB.")
            }
        }
    }
    catch { }

    # 4. Power state (laptops on battery — dangerous for long tasks)
    try {
        $batt = Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($batt -and $batt.BatteryStatus -eq 1) {
            # 1 = Discharging
            $issues.Add('Laptop is running on battery. Long maintenance tasks should run on AC power.')
        }
    }
    catch { }

    # 5. Edition-specific notes
    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        if ($os.Caption -match 'Home') {
            $issues.Add('Windows Home edition detected — some DISM/WinSxS options may be unavailable.')
        }
    }
    catch { }

    # 6. SSD + Prefetch
    $ssd = Test-SsdDetected
    if ($ssd -and ($Tasks | Where-Object Name -eq 'Clean Prefetch')) {
        $issues.Add('SSD detected — Clean Prefetch is not recommended and will be skipped.')
    }

    # Log everything
    if ($issues.Count -gt 0 -and $Context.OnLog) {
        foreach ($i in $issues) { & $Context.OnLog "[PREFLIGHT] $i" 'WARN' }
    }
    return $issues.ToArray()
}

function Test-SsdDetected {
    if ($null -ne $script:SsdCache) { return $script:SsdCache }
    $found = $false
    try {
        $letter = $env:SystemDrive.TrimEnd(':')
        $num = (Get-Partition -DriveLetter $letter -ErrorAction Stop | Get-Disk -ErrorAction Stop | Select-Object -First 1).Number
        $pd = Get-PhysicalDisk -ErrorAction Stop | Where-Object { [string]$_.DeviceId -eq [string]$num } | Select-Object -First 1
        if ($pd) { $found = ("$($pd.MediaType)" -eq 'SSD') }
    }
    catch { }
    $script:SsdCache = $found
    return $found
}
