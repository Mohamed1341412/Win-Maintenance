using module ..\WinMaintenance.psd1

Describe 'Clean Temporary Files' {
    BeforeAll {
        $task = Get-MaintenanceTask 'Clean Temporary Files'
        $script:tmpRoot = Join-Path $TestDrive 'MaintenanceBackup'
        New-Item $script:tmpRoot -ItemType Directory -Force | Out-Null
        $script:log = Join-Path $TestDrive 'log.txt'
    }
    It 'returns Simulated under DryRun' {
        $ctx = @{ DryRun = $true; BackupRoot = $script:tmpRoot; DismLogsChoice = 'Skip'
            CancelFile = (Join-Path $script:tmpRoot 'cancel.flag'); WorkDir = $script:tmpRoot
            ProgressFile = (Join-Path $script:tmpRoot 'prog.txt'); TimeoutSeconds = 600
            TaskName = 'Clean Temporary Files'; LogFile = $script:log; OnLog = $null 
        }
        $r = & $task.Execute $ctx
        $r.Status | Should -Be 'Simulated'
    }
    It 'removes temp files in live mode (scoped)' {
        # Sandbox: write test file into a scoped subdir, then simulate TEMP by setting env var
        $fakeTemp = Join-Path $TestDrive 'faketemp'
        New-Item $fakeTemp -ItemType Directory -Force | Out-Null
        'x' | Out-File (Join-Path $fakeTemp 'a.txt')
        $old = $env:TEMP
        try {
            $env:TEMP = $fakeTemp
            $ctx = @{ DryRun = $false; BackupRoot = $script:tmpRoot; DismLogsChoice = 'Skip'
                CancelFile = (Join-Path $script:tmpRoot 'cancel.flag'); WorkDir = $script:tmpRoot
                ProgressFile = (Join-Path $script:tmpRoot 'prog.txt'); TimeoutSeconds = 600
                TaskName = 'Clean Temporary Files'; LogFile = $script:log; OnLog = $null 
            }
            $r = & $task.Execute $ctx
            $r.Status | Should -Be 'Completed'
            Test-Path (Join-Path $fakeTemp 'a.txt') | Should -BeFalse
        }
        finally { $env:TEMP = $old }
    }
}
