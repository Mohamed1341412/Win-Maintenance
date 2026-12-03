using module ..\WinMaintenance.psd1

Describe 'Sequential path' {
    AfterAll { Unregister-MaintenanceTask 'SynSeq' }
    It 'runs a sequential task to completion' {
        Register-MaintenanceTask -Name 'SynSeq' -RequiresAdmin $false -TimeoutSeconds 30 `
            -Tags @('sequential') -Execute { param($ctx) return @{ Status = 'Completed'; Message = 'ok' } }
        $ctx = [TaskContext]::new()
        $ctx.DryRun = $false
        $ctx.BackupRoot = Join-Path $TestDrive 'bk'
        $ctx.Token = [System.Threading.CancellationToken]::None
        $results = Invoke-MaintenanceRun -Tasks @(Get-MaintenanceTask 'SynSeq') -Context $ctx
        $results['SynSeq'].Status  | Should -Be 'Completed'
        $results['SynSeq'].Success | Should -BeTrue
    }
}

Describe 'Cancellation' {
    AfterAll { Unregister-MaintenanceTask 'SynCancel' }
    It 'records selected tasks as Cancelled without running them' {
        Register-MaintenanceTask -Name 'SynCancel' -RequiresAdmin $false -TimeoutSeconds 30 `
            -Tags @('parallel') -Execute { param($ctx) return @{ Status = 'Completed' } }
        $cts = [System.Threading.CancellationTokenSource]::new()
        $cts.Cancel()
        $ctx = [TaskContext]::new()
        $ctx.DryRun = $true
        $ctx.BackupRoot = Join-Path $TestDrive 'bk'
        $ctx.Token = $cts.Token
        $results = Invoke-MaintenanceRun -Tasks @(Get-MaintenanceTask 'SynCancel') -Context $ctx
        $results['SynCancel'].Status  | Should -Be 'Cancelled'
        $results['SynCancel'].Message | Should -Match 'Not started'
    }
}

Describe 'Timeout enforcement' {
    AfterAll { Unregister-MaintenanceTask 'SynSlow' }
    It 'fails a sequential task that exceeds its timeout' {
        Register-MaintenanceTask -Name 'SynSlow' -RequiresAdmin $false -TimeoutSeconds 1 `
            -Tags @('sequential') -Execute { param($ctx) Start-Sleep -Seconds 15; return @{ Status = 'Completed' } }
        $ctx = [TaskContext]::new()
        $ctx.DryRun = $false
        $ctx.BackupRoot = Join-Path $TestDrive 'bk'
        $ctx.Token = [System.Threading.CancellationToken]::None
        $results = Invoke-MaintenanceRun -Tasks @(Get-MaintenanceTask 'SynSlow') -Context $ctx
        $results['SynSlow'].Status  | Should -Be 'ERROR'
        $results['SynSlow'].Message | Should -Match 'Timed out'
    }
}

Describe 'ConvertTo-TaskResult legacy mapping' {
    It 'maps legacy shapes and unknown statuses' {
        InModuleScope WinMaintenance {
            (ConvertTo-TaskResult -Raw @{ Status = 'error'; Details = 'boom' } -FallbackName 'X').Status | Should -Be 'ERROR'
            (ConvertTo-TaskResult -Raw @{ Status = 'error'; Details = 'boom' } -FallbackName 'X').Message | Should -Be 'boom'
            (ConvertTo-TaskResult -Raw @{ Status = 'Simulated thing' } -FallbackName 'Y').Status | Should -Be 'Simulated'
            (ConvertTo-TaskResult -Raw @{ Status = 'Weird' } -FallbackName 'Z').Status | Should -Be 'ERROR'
        }
    }
}

Describe 'Rollback plan is valid PowerShell' {
    It 'produces a parseable Rollback.ps1' {
        InModuleScope WinMaintenance {
            $bk = Join-Path ([System.IO.Path]::GetTempPath()) ("rbtest_" + [guid]::NewGuid().ToString('N'))
            New-Item -Path $bk -ItemType Directory -Force | Out-Null
            try {
                $tr = [TaskResult]::Completed('Export Registry', 'ok')
                $tr.Artifacts = @{ RollbackHint = 'reg import "C:\x.reg"'; BackupPath = 'C:\x.reg' }
                $tr2 = [TaskResult]::Completed('Clean WinSxS Components', 'ok')
                $tr2.Artifacts = @{ RollbackHint = '# WinSxS cleanup is not reversible.' }
                $results = @{ 'Export Registry' = $tr; 'Clean WinSxS Components' = $tr2 }
                $path = Export-RollbackPlan -BackupRoot $bk -Results $results -RegistryBackupPath $null
                { [scriptblock]::Create((Get-Content $path -Raw)) } | Should -Not -Throw
            }
            finally { Remove-Item $bk -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }
}

Describe 'Job init covers every command the tasks call' {
    It 'resolves all command names used in task bodies' {
        InModuleScope WinMaintenance {
            $ps = [powershell]::Create()
            try {
                $null = $ps.AddScript((Get-JobInitScript).ToString()).Invoke()
                $missing = foreach ($t in Get-MaintenanceTask) {
                    $names = $t.Execute.Ast.FindAll({ param($a) $a -is [System.Management.Automation.Language.CommandAst] }, $true) |
                    ForEach-Object { $_.GetCommandName() } | Where-Object { $_ } | Sort-Object -Unique
                    foreach ($n in $names) {
                        $ps.Commands.Clear()
                        $null = $ps.AddCommand('Get-Command').AddParameter('Name', $n).AddParameter('ErrorAction', 'SilentlyContinue')
                        if (-not $ps.Invoke()) { "$($t.Name): $n" }
                    }
                }
                $missing | Should -BeNullOrEmpty
            }
            finally { $ps.Dispose() }
        }
    }
}

Describe 'Live parallel path with an external tool' {
    AfterAll { Unregister-MaintenanceTask 'SynExit3' }
    It 'propagates the tool exit code through Start-Job' {
        Register-MaintenanceTask -Name 'SynExit3' -RequiresAdmin $false -TimeoutSeconds 60 -Tags @('parallel') -Execute {
            param($ctx)
            $exit = Invoke-ExternalToolWithCancel -FilePath 'cmd.exe' -Arguments @('/c', 'exit 3') `
                -CancelFile $ctx.CancelFile -TimeoutSeconds $ctx.TimeoutSeconds -LogFile $ctx.LogFile
            return @{ Status = 'Completed'; Message = "exit=$exit" }
        }
        $ctx = [TaskContext]::new()
        $ctx.DryRun = $false
        $ctx.BackupRoot = Join-Path $TestDrive 'bk'
        $ctx.Token = [System.Threading.CancellationToken]::None
        $results = Invoke-MaintenanceRun -Tasks @(Get-MaintenanceTask 'SynExit3') -Context $ctx
        $results['SynExit3'].Status  | Should -Be 'Completed'
        $results['SynExit3'].Message | Should -Be 'exit=3'
    }
}

Describe 'Cancel mid-run' {
    AfterAll { Unregister-MaintenanceTask 'SynLong' }
    It 'cancels a running external tool well before its natural end' {
        Register-MaintenanceTask -Name 'SynLong' -RequiresAdmin $false -TimeoutSeconds 120 -Tags @('parallel') -Execute {
            param($ctx)
            $null = Invoke-ExternalToolWithCancel -FilePath 'cmd.exe' -Arguments @('/c', 'ping -n 60 127.0.0.1 >nul') `
                -CancelFile $ctx.CancelFile -TimeoutSeconds $ctx.TimeoutSeconds -LogFile $ctx.LogFile
            return @{ Status = 'Completed' }
        }
        $cts = [System.Threading.CancellationTokenSource]::new()
        $ctx = [TaskContext]::new()
        $ctx.DryRun = $false
        $ctx.BackupRoot = Join-Path $TestDrive 'bk'
        $ctx.CancelFile = Join-Path $TestDrive 'cancel.flag'
        $ctx.Token = $cts.Token
        $null = Start-Job -ScriptBlock { param($f) Start-Sleep 3; New-Item $f -ItemType File -Force } -ArgumentList $ctx.CancelFile
        $cts.CancelAfter(3000)
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $results = Invoke-MaintenanceRun -Tasks @(Get-MaintenanceTask 'SynLong') -Context $ctx
        $sw.Stop()
        $results['SynLong'].Status | Should -Be 'Cancelled'
        $sw.Elapsed.TotalSeconds | Should -BeLessThan 30
    }
}
