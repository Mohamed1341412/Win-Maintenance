using module ..\WinMaintenance.psd1

Describe 'Invoke-MaintenanceRun' {
    It 'round-trips a synthetic task through the parallel path' {
        $logSink = [System.Collections.Generic.List[string]]::new()
        $logCb = { param($m, $l) $logSink.Add("$l|$m") }
        $progCb = { param($r) }
        $ctx = [TaskContext]::new()
        $ctx.DryRun = $true
        $ctx.BackupRoot = Join-Path $TestDrive 'bk'
        $ctx.CancelFile = Join-Path $TestDrive 'cancel.flag'
        $ctx.PauseFile = Join-Path $TestDrive 'pause.flag'
        $ctx.Token = [System.Threading.CancellationToken]::None
        $ctx.OnLog = $logCb
        $ctx.OnTaskProgress = $progCb

        # Use a real registered task to exercise the full path end-to-end
        $tasks = @(Get-MaintenanceTask 'Clean Temporary Files')

        $results = Invoke-MaintenanceRun -Tasks $tasks -Context $ctx
        $results['Clean Temporary Files'].Status | Should -Be 'Simulated'
        $results['Clean Temporary Files'].Duration.Ticks | Should -BeGreaterThan 0
    }
}
