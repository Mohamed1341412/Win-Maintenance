using module ..\WinMaintenance.psd1

Describe 'TaskResult factory' {
    It 'Completed sets Success=true and Status=Completed' {
        $r = [TaskResult]::Completed('X', 'ok')
        $r.Success | Should -BeTrue
        $r.Status  | Should -Be 'Completed'
    }
    It 'Failed sets Status=ERROR and Success=false' {
        $r = [TaskResult]::Failed('X', 'boom')
        $r.Status  | Should -Be 'ERROR'
        $r.Success | Should -BeFalse
    }
    It 'Cancelled is not Success' {
        $r = [TaskResult]::Cancelled('X')
        $r.Success | Should -BeFalse
    }
}

Describe 'Task registry' {
    BeforeAll {
        # The module auto-registers the built-in tasks on import.
    }
    It 'has 11 built-in tasks' {
        (Get-MaintenanceTask).Count | Should -BeGreaterOrEqual 11
    }
    It 'registers tasks with valid MaintenanceTask instances' {
        (Get-MaintenanceTask 'Clean Temporary Files') | Should -BeOfType ([MaintenanceTask])
    }
}
