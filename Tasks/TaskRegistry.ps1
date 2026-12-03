# Tasks/TaskRegistry.ps1 — task registration helper.

$script:TaskRegistry = [ordered]@{}

function Register-MaintenanceTask {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Name,
        [string]   $Description = '',
        [bool]     $RequiresAdmin = $true,
        [bool]     $Destructive = $false,
        [bool]     $DefaultEnabled = $true,
        [int]      $Weight = 10,
        [int]      $TimeoutSeconds = 600,
        [int]      $Order = 100,
        [double]   $RequiredFreeGB = 0,
        [bool]     $RequiresRestorePoint = $false,
        [string[]] $Tags = @('parallel'),
        [string[]] $RequiredTools = @(),
        [Parameter(Mandatory)] [scriptblock] $Execute
    )
    if ($script:TaskRegistry.Contains($Name)) { throw "Task '$Name' already registered." }
    if (($Tags -contains 'parallel') -eq ($Tags -contains 'sequential')) {
        throw "Task '$Name' must have exactly one of 'parallel' or 'sequential' tags."
    }
    if ($Weight -le 0 -or $TimeoutSeconds -le 0) { throw "Task '$Name': Weight and TimeoutSeconds must be > 0." }
    $t = [MaintenanceTask]::new()
    $t.Name = $Name
    $t.Description = $Description
    $t.RequiresAdmin = $RequiresAdmin
    $t.Destructive = $Destructive
    $t.DefaultEnabled = $DefaultEnabled
    $t.Weight = $Weight
    $t.TimeoutSeconds = $TimeoutSeconds
    $t.Order = $Order
    $t.RequiredFreeGB = $RequiredFreeGB
    $t.RequiresRestorePoint = $RequiresRestorePoint
    $t.Tags = $Tags
    $t.RequiredTools = $RequiredTools
    $t.Execute = $Execute
    $script:TaskRegistry[$Name] = $t
}

function Get-MaintenanceTask {
    [CmdletBinding()]
    param([string]$Name)
    if ($Name) {
        if (-not $script:TaskRegistry.Contains($Name)) { Write-Error "No task registered named '$Name'."; return }
        return $script:TaskRegistry[$Name]
    }
    return @($script:TaskRegistry.Values)
}

function Unregister-MaintenanceTask {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)
    if ($script:TaskRegistry.Contains($Name)) { $script:TaskRegistry.Remove($Name) }
}
