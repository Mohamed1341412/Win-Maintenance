function Invoke-WinMaintenance {
    [CmdletBinding()]
    param(
        [string[]] $TaskName,
        [switch]   $Live,
        [switch]   $AllowDestructive,
        [string]   $BackupRoot,
        [ValidateSet('Skip', 'Archive', 'Delete')] [string] $DismLogs = 'Skip',
        [int]      $TempMinAgeHours = 0
    )
    $tasks = if ($TaskName) { @($TaskName | ForEach-Object { Get-MaintenanceTask -Name $_ -ErrorAction Stop }) }
    else { @(Get-MaintenanceTask | Where-Object DefaultEnabled) }
    if ($Live -and -not $AllowDestructive) {
        $skipped = @($tasks | Where-Object Destructive)
        if ($skipped.Count) { Write-Warning "Skipping destructive task(s) (use -AllowDestructive): $($skipped.Name -join ', ')" }
        $tasks = @($tasks | Where-Object { -not $_.Destructive })
    }
    if (-not $BackupRoot) {
        $BackupRoot = if ($Live) { Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) ('WinMaintenance\Backup_' + (Get-Date -Format 'yyyyMMdd_HHmm')) }
        else { Join-Path $env:TEMP ('Maintenance_DryRun_' + (Get-Date -Format 'yyyyMMdd_HHmmss')) }
    }
    $ctx = New-TaskContext -Property @{ DryRun = (-not $Live); BackupRoot = $BackupRoot; DismLogsChoice = $DismLogs; TempMinAgeHours = $TempMinAgeHours }
    $ctx.Token = [System.Threading.CancellationToken]::None
    $ctx.OnLog = { param($m, $l) Write-Verbose "[$l] $m" }
    $results = Invoke-MaintenanceRun -Tasks $tasks -Context $ctx
    $results.GetEnumerator() | Sort-Object Key | ForEach-Object {
        [pscustomobject]@{ Task = $_.Key; Status = $_.Value.Status; FreedMB = [Math]::Round($_.Value.FreedBytes / 1MB, 2); Message = $_.Value.Message }
    }
}
