#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ============================================================
# Classes — must live at top level of the psm1 so `using module` exports them
# ============================================================

class TaskResult {
    [string]   $Name
    [ValidateSet('Completed', 'Simulated', 'Cancelled', 'Skipped', 'ERROR')]
    [string]   $Status = 'Completed'
    [string]   $Message = ''
    [bool]     $Success = $true
    [long]     $FreedBytes = 0
    [int]      $FilesRemoved = 0
    [timespan] $Duration = [timespan]::Zero
    [string[]] $Warnings = @()
    [hashtable] $Artifacts = @{}

    static [TaskResult] Completed([string]$n, [string]$m) {
        $r = [TaskResult]::new(); $r.Name = $n; $r.Status = 'Completed'; $r.Message = $m; $r.Success = $true; return $r
    }
    static [TaskResult] Simulated([string]$n, [string]$m) {
        $r = [TaskResult]::new(); $r.Name = $n; $r.Status = 'Simulated'; $r.Message = $m; $r.Success = $true; return $r
    }
    static [TaskResult] Cancelled([string]$n, [string]$m) {
        $r = [TaskResult]::new(); $r.Name = $n; $r.Status = 'Cancelled'; $r.Message = $m; $r.Success = $false; return $r
    }
    static [TaskResult] Skipped([string]$n, [string]$m) {
        $r = [TaskResult]::new(); $r.Name = $n; $r.Status = 'Skipped'; $r.Message = $m; $r.Success = $true; return $r
    }
    static [TaskResult] Failed([string]$n, [string]$m) {
        $r = [TaskResult]::new(); $r.Name = $n; $r.Status = 'ERROR'; $r.Message = $m; $r.Success = $false; return $r
    }
    static [TaskResult] Completed([string]$n) { return [TaskResult]::Completed($n, '') }
    static [TaskResult] Simulated([string]$n) { return [TaskResult]::Simulated($n, '') }
    static [TaskResult] Cancelled([string]$n) { return [TaskResult]::Cancelled($n, 'Cancelled by user') }
    static [TaskResult] Skipped([string]$n) { return [TaskResult]::Skipped($n, '') }
}

class MaintenanceTask {
    [string]   $Name
    [string]   $Description = ''
    [bool]     $RequiresAdmin = $true
    [bool]     $Destructive = $false
    [bool]     $DefaultEnabled = $true
    [int]      $Weight = 10
    [int]      $TimeoutSeconds = 600
    [int]      $Order = 100
    [double]   $RequiredFreeGB = 0
    [bool]     $RequiresRestorePoint = $false
    [string[]] $Tags = @('parallel')       # 'parallel' | 'sequential' | 'destructive'
    [string[]] $RequiredTools = @()        # external executables this task needs on PATH
    [scriptblock] $Execute                 # ($ctx) -> [PSCustomObject] or [TaskResult]
}

class TaskContext {
    [bool]     $DryRun
    [string]   $BackupRoot
    [string]   $DismLogsChoice = 'Skip'
    [int]      $TempMinAgeHours = 0
    [string]   $WorkDir
    [string]   $CancelFile
    [string]   $PauseFile
    [System.Threading.CancellationToken] $Token
    [scriptblock] $OnLog            # (msg, level) — invoked on the runner thread
    [scriptblock] $OnTaskProgress   # ([TaskResult]) — invoked on caller thread
}

# ============================================================
# Load dependencies & sub-scripts (order matters)
# ============================================================

$script:WpfAvailable = $true
try {
    Add-Type -AssemblyName PresentationFramework, System.Windows.Forms, WindowsBase, System.Drawing -ErrorAction Stop
}
catch {
    $script:WpfAvailable = $false
    Write-Verbose "WPF/WinForms assemblies unavailable: $($_.Exception.Message)"
}

$script:ModuleRoot = $PSScriptRoot

. (Join-Path $PSScriptRoot 'Private\Helpers.ps1')
. (Join-Path $PSScriptRoot 'Private\Preflight.ps1')
. (Join-Path $PSScriptRoot 'Private\Reporting.ps1')
. (Join-Path $PSScriptRoot 'Private\Runner.ps1')
. (Join-Path $PSScriptRoot 'Tasks\TaskRegistry.ps1')
. (Join-Path $PSScriptRoot 'Tasks\SystemTasks.ps1')
. (Join-Path $PSScriptRoot 'Public\Start-WinMaintenance.ps1')
. (Join-Path $PSScriptRoot 'Public\Invoke-WinMaintenance.ps1')

Export-ModuleMember -Function @(
    'Start-WinMaintenance',
    'Get-MaintenanceTask',
    'Register-MaintenanceTask',
    'Unregister-MaintenanceTask',
    'Invoke-MaintenanceRun'
    'New-TaskContext'
    'Invoke-WinMaintenance'
)
