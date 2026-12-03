using module .\WinMaintenance.psd1

if (Get-MaintenanceTask | Where-Object { $_.Name -like 'Syn*' }) {
    throw 'Registry polluted by test tasks. Run this script in a fresh process: pwsh -NoProfile -File smoke-dry.ps1'
}
$ctx = [TaskContext]::new()
$ctx.DryRun = $true
$ctx.BackupRoot = Join-Path $env:TEMP 'WM_Smoke_Dry'
$ctx.Token = [System.Threading.CancellationToken]::None
$ctx.OnLog = [scriptblock]::Create('param($m,$l) Write-Host "[$l] $m"')
$ctx.OnTaskProgress = [scriptblock]::Create('param($r) Write-Host ("{0}: {1}" -f $r.Name,$r.Status)')

$tasks = @(Get-MaintenanceTask | Where-Object DefaultEnabled)
$r = Invoke-MaintenanceRun -Tasks $tasks -Context $ctx

$r.GetEnumerator() | Sort-Object Key | ForEach-Object {
    '{0,-28} {1,-10} {2}' -f $_.Key, $_.Value.Status, $_.Value.Message
}
"WorkDir:    $($ctx.WorkDir)"
"CancelFile: $($ctx.CancelFile)"
"PauseFile:  $($ctx.PauseFile)"
Get-ChildItem $ctx.BackupRoot | Select-Object Name, Length
[scriptblock]::Create((Get-Content (Join-Path $ctx.BackupRoot 'Rollback.ps1') -Raw)) | Out-Null
'Rollback.ps1 parses OK'
