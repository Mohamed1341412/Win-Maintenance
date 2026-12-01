<#
.SYNOPSIS
    Scaffolds the WinMaintenance module folder structure.
.NOTES
    Step 0 — run this first. Edit $Root to the path of your choice.
#>

[CmdletBinding()]
param(
    [string] $Root = 'C:\Tools\WinMaintenance'    # <-- EDIT THIS PATH
)

$ErrorActionPreference = 'Stop'

$tree = [ordered]@{
    ''                             = @()
    'Public'                       = @('Start-WinMaintenance.ps1','New-WinMaintenanceWorkspace.ps1')
    'Private'                      = @('Helpers.ps1','Preflight.ps1','Reporting.ps1','Runner.ps1')
    'Tasks'                        = @('TaskRegistry.ps1','SystemTasks.ps1')
    'UI'                           = @('MainWindow.xaml')
    'UI\ViewModels'                = @()
    'Tests'                        = @('Classes.Tests.ps1','Clean.TempFiles.Tests.ps1','Runner.Tests.ps1')
    ''                             = @('WinMaintenance.psd1','WinMaintenance.psm1','README.md')
}

Write-Host "Scaffolding WinMaintenance at $Root" -ForegroundColor Cyan
New-Item -Path $Root -ItemType Directory -Force | Out-Null

foreach ($dir in $tree.Keys) {
    $full = if ($dir) { Join-Path $Root $dir } else { $Root }
    if (-not (Test-Path $full)) {
        New-Item -Path $full -ItemType Directory -Force | Out-Null
        Write-Host "  [dir ] $full" -ForegroundColor DarkGray
    }
    foreach ($file in $tree[$dir]) {
        $path = Join-Path $full $file
        if (-not (Test-Path $path)) {
            "# TODO: paste $file" | Out-File -FilePath $path -Encoding UTF8
            Write-Host "  [file] $path" -ForegroundColor DarkGray
        }
    }
}

Write-Host "`nDone. Next: paste the file contents, then:" -ForegroundColor Green
Write-Host "  Import-Module '$Root\WinMaintenance.psd1' -Force" -ForegroundColor Yellow
Write-Host "  Start-WinMaintenance" -ForegroundColor Yellow