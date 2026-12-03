using module .\WinMaintenance.psd1
$ctx = [TaskContext]::new()
$ctx.DryRun = $false
$ctx.BackupRoot = Join-Path $env:LOCALAPPDATA 'WM Smoke With Spaces'
$ctx.Token = [System.Threading.CancellationToken]::None
$ctx.OnLog = [scriptblock]::Create('param($m,$l) Write-Host "[$l] $m"')
$tasks = @(Get-MaintenanceTask 'Clean Temporary Files'; Get-MaintenanceTask 'Export Registry')
$r = Invoke-MaintenanceRun -Tasks $tasks -Context $ctx
$r.GetEnumerator() | Sort-Object Key | ForEach-Object { '{0,-24} {1,-10} {2}' -f $_.Key, $_.Value.Status, $_.Value.Message }
"WorkDir present:    $(Test-Path $ctx.WorkDir)"
"BackupRoot present: $(Test-Path $ctx.BackupRoot)"
Get-ChildItem $ctx.WorkDir | Select-Object Name, Length
Get-ChildItem $ctx.BackupRoot | Select-Object Name, Length
$regLog = Join-Path $ctx.WorkDir 'MaintLog_Export_Registry.txt'
if (Test-Path $regLog) { Get-Content $regLog -Raw } else { 'Export Registry log absent - task was skipped (not elevated)' }
Select-String -Path (Join-Path $ctx.BackupRoot 'Rollback.ps1') -Pattern 'reg import'
