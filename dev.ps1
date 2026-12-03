$root = $PSScriptRoot
# Fresh process each time: class changes don't reload via Import-Module -Force
pwsh -NoProfile -Command "Import-Module '$root\WinMaintenance.psd1' -Force; (Get-MaintenanceTask).Count; `$r = Invoke-Pester '$root\Tests' -Output Detailed -PassThru; Get-MaintenanceTask | Where-Object Name -like 'Syn*'; if (`$r.FailedCount -gt 0) { exit 1 }"
if ($LASTEXITCODE) { throw 'Pester failed.' }
pwsh -NoProfile -File (Join-Path $root 'smoke-dry.ps1')
if ($LASTEXITCODE) { throw 'smoke-dry failed.' }
if (-not (Get-Module -ListAvailable PSScriptAnalyzer)) { Install-Module PSScriptAnalyzer -Scope CurrentUser -Force }
$findings = Invoke-ScriptAnalyzer -Path $root -Recurse -Settings (Join-Path $root 'PSScriptAnalyzerSettings.psd1')
if ($findings) { $findings | Format-Table RuleName, Severity, ScriptName, Line, Message -AutoSize }
$errs = @($findings | Where-Object Severity -eq 'Error')
if ($errs.Count) { throw "PSScriptAnalyzer: $($errs.Count) error-severity finding(s)." }
'Analyzer: clean'
