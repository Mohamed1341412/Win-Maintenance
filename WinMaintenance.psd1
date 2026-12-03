@{
    RootModule           = 'WinMaintenance.psm1'
    ModuleVersion        = '2.0.0'
    GUID                 = 'a9c1f4a2-8b3e-4c2a-b1f8-1e2d3c4b5a6f'
    Author               = 'Nohamed Bakr'
    CompanyName          = 'Free Lance'
    Description          = 'Windows Maintenance Master — modular, testable, cancellable.'
    PowerShellVersion    = '5.1'
    CompatiblePSEditions = @('Desktop', 'Core')

    FunctionsToExport    = @(
        'Start-WinMaintenance',
        'Get-MaintenanceTask',
        'Register-MaintenanceTask',
        'Unregister-MaintenanceTask',
        'Invoke-MaintenanceRun'
        'New-TaskContext'
        'Invoke-WinMaintenance'
    )
    CmdletsToExport      = @()
    VariablesToExport    = @()
    AliasesToExport      = @()

    FileList             = @(
        'WinMaintenance.psm1',
        'Public\Start-WinMaintenance.ps1',
        'Public\Invoke-WinMaintenance.ps1'
        'Private\Helpers.ps1',
        'Private\Preflight.ps1',
        'Private\Reporting.ps1',
        'Private\Runner.ps1',
        'Tasks\TaskRegistry.ps1',
        'Tasks\SystemTasks.ps1',
        'UI\MainWindow.xaml'
    )
}
