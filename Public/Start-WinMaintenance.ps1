# Public/Start-WinMaintenance.ps1 — entry point that loads XAML and drives Invoke-MaintenanceRun.

function Start-WinMaintenance {
    [CmdletBinding()]
    param()

    # Initialize script-scope variables early so StrictMode guards work
    $script:Sync = $null
    $script:CurrentCtx = $null
    $script:Cts = $null
    $script:RunnerPowerShell = $null
    $script:RunnerHandle = $null
    $script:InstanceMutex = $null
    $script:LastLogLine = @{}; $script:RunWeights = $null; $script:RunStart = $null; $script:IsRunning = $false
    $script:LogOffsets = @{}; $script:PollTimer = $null; $script:CpuCounter = $null; $script:MemCounter = $null

    if ($env:OS -ne 'Windows_NT') { throw 'WinMaintenance requires Windows.' }
    if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA) {
        throw 'Start-WinMaintenance must run on an STA thread. Use: powershell.exe -STA -NoProfile -Command "Import-Module .\WinMaintenance.psd1; Start-WinMaintenance"'
    }
    if (-not $script:WpfAvailable -or -not ('Windows.Markup.XamlReader' -as [type])) {
        throw 'WPF assemblies failed to load. Use Windows PowerShell 5.1 or PowerShell 7 on Windows.'
    }
    if (-not ('WinMaint.TaskItem' -as [type])) {
        Add-Type -TypeDefinition @'
using System.ComponentModel;
namespace WinMaint {
  public class TaskItem : INotifyPropertyChanged {
    public event PropertyChangedEventHandler PropertyChanged;
    string _name, _desc, _status = "Pending", _color = "#94A3B8";
    double _progress; bool _sel, _can = true, _destr;
    void N(string p) { var h = PropertyChanged; if (h != null) h(this, new PropertyChangedEventArgs(p)); }
    public string Name        { get { return _name; }     set { _name = value;     N("Name"); } }
    public string Description { get { return _desc; }     set { _desc = value;     N("Description"); } }
    public string Status      { get { return _status; }   set { _status = value;   N("Status"); } }
    public string StatusColor { get { return _color; }    set { _color = value;    N("StatusColor"); } }
    public double Progress    { get { return _progress; } set { _progress = value; N("Progress"); } }
    public bool IsSelected    { get { return _sel; }      set { if (_sel != value)   { _sel = value;   N("IsSelected"); } } }
    public bool CanToggle     { get { return _can; }      set { if (_can != value)   { _can = value;   N("CanToggle"); } } }
    public bool IsDestructive { get { return _destr; }    set { if (_destr != value) { _destr = value; N("IsDestructive"); } } }
  }
}
'@
    }

    if (-not (Test-IsAdmin)) {
        $modulePath = Join-Path $script:ModuleRoot 'WinMaintenance.psd1'
        $cmd = "Import-Module '$($modulePath -replace "'","''")' -Force; Start-WinMaintenance"
        $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cmd))
        try {
            Start-Process -FilePath (Get-Process -Id $PID).Path -Verb RunAs -ArgumentList @(
                '-STA', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $enc)
        }
        catch { Write-Warning 'Elevation declined.' }
        return
    }

    # Single-instance guard
    $script:InstanceMutex = [System.Threading.Mutex]::new($false, 'Local\WinMaintenance_SingleInstance')
    $owned = $false
    try { $owned = $script:InstanceMutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
    if (-not $owned) {
        [System.Windows.MessageBox]::Show('WinMaintenance is already running.', 'WinMaintenance',
            [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Information) | Out-Null
        $script:InstanceMutex.Dispose(); $script:InstanceMutex = $null; return
    }

    try {
        # Load XAML
        $xamlPath = Join-Path $script:ModuleRoot 'UI\MainWindow.xaml'
        if (-not (Test-Path $xamlPath)) { throw "UI file not found: $xamlPath" }
        try {
            $xaml = Get-Content -Path $xamlPath -Raw -ErrorAction Stop
            $reader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($xaml))
            $window = [Windows.Markup.XamlReader]::Load($reader)
        }
        catch {
            throw "Failed to load UI XAML ($xamlPath). If it still holds the scaffold placeholder, paste the real XAML. Inner: $($_.Exception.Message)"
        }

        # --- elements ---
        $btnSelectAll = $window.FindName('btnSelectAll'); $btnSelectNone = $window.FindName('btnSelectNone')
        $btnOpenReport = $window.FindName('btnOpenReport'); $btnOpenFolder = $window.FindName('btnOpenFolder')
        $cmbDismLogs = $window.FindName('cmbDismLogs')
        $cmbTheme = $window.FindName('cmbTheme')
        $rbDryRun = $window.FindName('rbDryRun')
        $mainProgress = $window.FindName('MainProgress')
        $currentTask = $window.FindName('CurrentTaskLabel')
        $progressPercent = $window.FindName('ProgressPercent')
        $eta = $window.FindName('ETA')
        $resourceCpu = $window.FindName('ResourceCpu')
        $resourceMem = $window.FindName('ResourceMem')
        $taskProgressItems = $window.FindName('TaskProgressItems')
        $logOutput = $window.FindName('LogOutput')
        $startBtn = $window.FindName('StartBtn')
        $pauseBtn = $window.FindName('PauseBtn')
        $stopBtn = $window.FindName('StopBtn')

        # --- state ---
        $script:SelectionFile = Join-Path $env:LOCALAPPDATA 'WinMaintenance\selection.json'
        $script:SettingsFile = Join-Path $env:LOCALAPPDATA 'WinMaintenance\settings.json'
        $script:TaskProgress = @{}                                  # name -> PSObject
        $script:Cts = $null
        $script:RunnerPowerShell = $null
        $script:RunnerHandle = $null

        # --- helpers for UI thread ---
        $appendLog = {
            param($msg, $level = 'INFO')
            $window.Dispatcher.Invoke([action] {
                    $logOutput.AppendText(("{0} [{1}] {2}`n" -f (Get-Date -Format 'HH:mm:ss'), $level, $msg))
                    $logOutput.ScrollToEnd()
                })
        }
        $updateTask = {
            param($r)
            $window.Dispatcher.Invoke([action] {
                    if ($script:TaskProgress.ContainsKey($r.Name)) {
                        $tp = $script:TaskProgress[$r.Name]
                        $tp.Status = $r.Status
                        $tp.Progress = if ($r.Status -in @('Completed', 'Simulated', 'Skipped', 'Cancelled', 'ERROR')) { 100 } else { $tp.Progress }
                        $tp.StatusColor = switch ($r.Status) {
                            'Completed' { 'Green' }
                            'Simulated' { 'Orange' }
                            'Skipped' { 'Purple' }
                            'Cancelled' { 'Red' }
                            'ERROR' { 'DarkRed' }
                            default { 'Gray' }
                        }
                        
                    }
                    $appendLog.Invoke(("{0}: {1} — {2}" -f $r.Name, $r.Status, $r.Message), $(
                            if ($r.Status -eq 'ERROR') { 'ERROR' } elseif ($r.Status -eq 'Completed') { 'INFO' } else { 'WARN' }
                        ))
                })
        }

        # --- populate tasks from registry ---
        $taskList = Get-MaintenanceTask
        $rows = New-Object 'System.Collections.ObjectModel.ObservableCollection[WinMaint.TaskItem]'
        $taskProgressItems.ItemsSource = $rows
        $saved = $null
        if (Test-Path $script:SelectionFile) {
            try { $saved = Get-Content $script:SelectionFile -Raw | ConvertFrom-Json } catch { }
        }
        foreach ($t in $taskList) {
            $match = $null
            foreach ($entry in @($saved)) {
                if ($null -eq $entry) { continue }
                $n = try { $entry.name } catch { $null }
                if ($n -eq $t.Name) { $match = $entry; break }
            }
            $row = [WinMaint.TaskItem]::new()
            $row.Name = $t.Name
            $row.Description = $t.Description
            $row.IsDestructive = [bool]$t.Destructive
            $row.IsSelected = if ($match) { [bool]$match.enabled } else { [bool]$t.DefaultEnabled }
            $script:TaskProgress[$t.Name] = $row
            $rows.Add($row)
        }

        # --- select all / none (Select all skips destructive tasks on purpose) ---
        $setAll = {
            param($state)
            foreach ($r in $rows) {
                if (-not $r.CanToggle) { continue }
                $r.IsSelected = if ($state) { -not $r.IsDestructive } else { $false }
            }
        }
        $btnSelectAll.Add_Click({ & $setAll $true })
        $btnSelectNone.Add_Click({ & $setAll $false })

        # --- "Manage DISM Logs" is only meaningful when the combo isn't Skip ---
        $dismRow = $rows | Where-Object Name -eq 'Manage DISM Logs' | Select-Object -First 1
        $syncDism = {
            if (-not $dismRow) { return }
            $sel = $cmbDismLogs.SelectedItem
            $skip = (-not $sel) -or ($sel.Content -eq 'Skip')
            if ($skip) { $dismRow.IsSelected = $false }
            $dismRow.CanToggle = -not $skip
        }
        $cmbDismLogs.Add_SelectionChanged({ & $syncDism })
        & $syncDism

        # --- open report / folder ---
        $btnOpenFolder.Add_Click({
                if ($script:CurrentCtx -and (Test-Path $script:CurrentCtx.BackupRoot)) {
                    Start-Process explorer.exe -ArgumentList ('"{0}"' -f $script:CurrentCtx.BackupRoot)
                }
            })
        $btnOpenReport.Add_Click({
                if (-not $script:CurrentCtx) { return }
                $rep = Get-ChildItem $script:CurrentCtx.BackupRoot -Filter 'Maintenance*.html' -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1
                if ($rep) { Start-Process $rep.FullName } else { $appendLog.Invoke('No report found yet.', 'WARN') }
            })

        # --- theme switcher: replace the brush resources; DynamicResource updates everything ---
        $themes = @{
            Light = @{
                WindowBgBrush = '#F4F7FA'; CardBgBrush = '#FFFFFF'; SubCardBgBrush = '#F8FAFC'; HeaderBgBrush = '#FFFFFF'
                BorderBrushNormal = '#D8E1EC'; TextPrimaryBrush = '#1E293B'; TextSecondaryBrush = '#64748B'
                TitleAccentBrush = '#1D4ED8'; PrimaryAccentBrush = '#2563EB'; SecondaryAccentBrush = '#E8799F'
                SecondaryTintBrush = '#FDF2F6'; ProgressTrackBrush = '#E2E8F0'; ProgressFillBrush = '#2563EB'
                SwitchOffTrackBrush = '#CBD5E1'; SwitchOnTrackBrush = '#2563EB'; SwitchThumbBrush = '#FFFFFF'
                LogBgBrush = '#F8FAFC'; LogTextBrush = '#1E293B'
            }
            Dark  = @{
                WindowBgBrush = '#0E0F13'; CardBgBrush = '#171921'; SubCardBgBrush = '#1E212B'; HeaderBgBrush = '#14161D'
                BorderBrushNormal = '#2E3240'; TextPrimaryBrush = '#E2E8F0'; TextSecondaryBrush = '#94A3B8'
                TitleAccentBrush = '#FBBF24'; PrimaryAccentBrush = '#8B5CF6'; SecondaryAccentBrush = '#FBBF24'
                SecondaryTintBrush = '#231F2E'; ProgressTrackBrush = '#262A36'; ProgressFillBrush = '#8B5CF6'
                SwitchOffTrackBrush = '#374151'; SwitchOnTrackBrush = '#8B5CF6'; SwitchThumbBrush = '#F8FAFC'
                LogBgBrush = '#111319'; LogTextBrush = '#CBD5E1'
            }
        }
        $applyTheme = {
            param($isDark)
            $pal = if ($isDark) { $themes.Dark } else { $themes.Light }
            foreach ($k in $pal.Keys) {
                $c = [System.Windows.Media.Color][System.Windows.Media.ColorConverter]::ConvertFromString($pal[$k])
                $window.Resources[$k] = [System.Windows.Media.SolidColorBrush]::new($c)
            }
        }
        $saveSettings = {
            try {
                $dir = Split-Path $script:SettingsFile -Parent
                if (-not (Test-Path $dir)) { New-Item $dir -ItemType Directory -Force | Out-Null }
                $json = [ordered]@{ theme = $cmbTheme.SelectedItem.Content } | ConvertTo-Json
                [IO.File]::WriteAllText($script:SettingsFile, $json, [Text.UTF8Encoding]::new($false))
            }
            catch { }
        }
        $cmbTheme.Add_SelectionChanged({
                $sel = $cmbTheme.SelectedItem
                if ($sel) { & $applyTheme ($sel.Content -eq 'Dark'); & $saveSettings }
            })
        # Restore the saved theme. Setting SelectedIndex fires the handler above, which applies it.
        if (Test-Path $script:SettingsFile) {
            try {
                $s = Get-Content $script:SettingsFile -Raw | ConvertFrom-Json
                if ($s.theme -eq 'Dark') { $cmbTheme.SelectedIndex = 1 }
            }
            catch { }
        }

        # --- progress timer ---
        $script:CpuCounter = [Diagnostics.PerformanceCounter]::new('Processor', '% Processor Time', '_Total'); [void]$script:CpuCounter.NextValue()
        $script:MemCounter = [Diagnostics.PerformanceCounter]::new('Memory', '% Committed Bytes In Use')
        $timer = [System.Windows.Threading.DispatcherTimer]::new()
        $timer.Interval = [TimeSpan]::FromSeconds(2)
        $timer.Add_Tick({
                try { 
                    $resourceCpu.Text = '{0:N0}%' -f $script:CpuCounter.NextValue(); 
                    $resourceMem.Text = '{0:N0}%' -f $script:MemCounter.NextValue() 
                } 
                catch { }
                if ($script:CurrentCtx -and $script:CurrentCtx.WorkDir -and $script:RunWeights) {
                    $terminal = @('Completed', 'Simulated', 'Skipped', 'Cancelled', 'ERROR')
                    $doneWeight = 0
                    foreach ($name in $script:RunWeights.Keys) {
                        $tp = $script:TaskProgress[$name]
                        $safe = ($name -replace '[^a-zA-Z0-9\-_]', '_')
                        $pf = Join-Path $script:CurrentCtx.WorkDir ("MaintProg_{0}.txt" -f $safe)
                        if (Test-Path $pf) {
                            $last = Get-Content $pf -Tail 1 -ErrorAction SilentlyContinue
                            if ($last -match '^\S+\|(\d+)\|' -and $tp.Status -notin $terminal) { $tp.Progress = [int]$Matches[1] }
                        }
                        if ($tp.Status -in $terminal) { $tp.Progress = 100 }
                        $doneWeight += $script:RunWeights[$name] * $tp.Progress / 100
                    }
                    $totalWeight = ($script:RunWeights.Values | Measure-Object -Sum).Sum
                    if ($totalWeight -gt 0) {
                        $pct = [Math]::Min(100, [Math]::Round(100 * $doneWeight / $totalWeight))
                        $mainProgress.Value = $pct
                        $progressPercent.Text = "$pct%"
                        $running = @($script:RunWeights.Keys | Where-Object { $script:TaskProgress[$_].Status -notin $terminal }).Count
                        $currentTask.Text = if ($running -gt 0) { "Current Task: $running running / $($script:RunWeights.Count) selected" } else { 'Current Task: finishing...' }
                        if ($pct -gt 0 -and $script:RunStart) {
                            $elapsed = ((Get-Date) - $script:RunStart).TotalSeconds
                            $eta.Text = [timespan]::FromSeconds($elapsed * (100 - $pct) / $pct).ToString('hh\:mm\:ss')
                        }
                    }
                    
                }
                # tail per-task logs
                $logDir = if ($script:CurrentCtx -and $script:CurrentCtx.WorkDir) { $script:CurrentCtx.WorkDir } else { $env:TEMP }
                Get-ChildItem $logDir -Filter 'MaintLog_*.txt' -ErrorAction SilentlyContinue | ForEach-Object {
                    $skip = if ($script:LogOffsets.ContainsKey($_.Name)) { $script:LogOffsets[$_.Name] } else { 0 }
                    $lines = @(Get-Content $_.FullName -ErrorAction SilentlyContinue)
                    for ($i = $skip; $i -lt $lines.Count; $i++) { $appendLog.Invoke($lines[$i], 'DEBUG') }
                    $script:LogOffsets[$_.Name] = $lines.Count
                }
            })
        $timer.Start()
        $drainQueues = {
            if (-not $script:Sync) { return }
            $item = $null
            while ($script:Sync.LogQueue.TryDequeue([ref]$item)) { $appendLog.Invoke($item.Msg, $item.Level) }
            while ($script:Sync.ResultQueue.TryDequeue([ref]$item)) { $updateTask.Invoke($item) }
        }
        $drain = [System.Windows.Threading.DispatcherTimer]::new()
        $drain.Interval = [TimeSpan]::FromMilliseconds(250)
        $drain.Add_Tick({ & $drainQueues })
        $drain.Start()

        # --- START ---
        $startBtn.Add_Click({
                $selected = @($rows | Where-Object IsSelected | ForEach-Object Name)
                if (-not $selected) { $appendLog.Invoke('No tasks selected.', 'WARN'); return }

                # persist selection
                $selDir = Split-Path $script:SelectionFile -Parent
                if (-not (Test-Path $selDir)) { New-Item $selDir -ItemType Directory -Force | Out-Null }
                @($taskList | ForEach-Object { [ordered]@{ name = $_.Name; enabled = ($selected -contains $_.Name) } }) |
                ConvertTo-Json | Out-File $script:SelectionFile -Encoding UTF8

                $dryRun = [bool]$rbDryRun.IsChecked
                $dismChoice = if ($cmbDismLogs.SelectedItem) { $cmbDismLogs.SelectedItem.Content } else { 'Skip' }

                if (-not $dryRun) {
                    $risky = @($taskList | Where-Object { ($_.Destructive -or $_.RequiresRestorePoint) -and ($selected -contains $_.Name) })
                    $lines = [System.Collections.Generic.List[string]]::new()
                    $destructive = @($risky | Where-Object Destructive)
                    if ($destructive.Count) { $lines.Add("Destructive task(s): $($destructive.Name -join ', ') - cannot be undone.") }
                    if ($risky.Count) {
                        $blocker = Get-RestorePointBlocker
                        if ($blocker) { $lines.Add("WARNING: no System Restore point will be created ($blocker). These tasks will run WITHOUT a rollback safety net.") }
                        else { $lines.Add('A System Restore point will be attempted before these run.') }
                    }
                    if ($dismChoice -eq 'Delete' -and ($selected -contains 'Manage DISM Logs')) {
                        $lines.Add('DISM/CBS logs will be deleted (a copy is archived in the backup folder first).')
                    }
                    if ($lines.Count) {
                        $res = [System.Windows.MessageBox]::Show(
                            (($lines -join "`n`n") + "`n`nContinue?"), 'Confirm live run',
                            [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning)
                        if ($res -ne [System.Windows.MessageBoxResult]::Yes) {
                            $appendLog.Invoke('Cancelled by user (confirmation).', 'WARN'); return
                        }
                    }
                }

                $script:Cts = [System.Threading.CancellationTokenSource]::new()
                $script:RunWeights = @{}
                foreach ($t in $taskList) { if ($selected -contains $t.Name) { $script:RunWeights[$t.Name] = $t.Weight } }
                $script:RunStart = Get-Date
                foreach ($r in $rows) {
                    if ($selected -notcontains $r.Name) { $r.Status = 'Not selected'; $r.StatusColor = '#94A3B8'; $r.Progress = 0 }
                }
                foreach ($name in $script:RunWeights.Keys) {
                    $script:TaskProgress[$name].Progress = 0
                    $script:TaskProgress[$name].Status = 'Pending'
                    $script:TaskProgress[$name].StatusColor = 'Gray'
                }
                
                $ctx = [TaskContext]::new()
                $ctx.DryRun = $dryRun
                $ctx.DismLogsChoice = $dismChoice
                $ctx.BackupRoot = if ($dryRun) { Join-Path $env:TEMP ("Maintenance_DryRun_" + (Get-Date -Format 'yyyyMMdd_HHmmss')) }
                else { Join-Path ([Environment]::GetFolderPath('Desktop')) ("Maintenance_Backup_" + (Get-Date -Format 'yyyyMMdd_HHmm')) }
                $ctx.WorkDir = Join-Path $env:TEMP ("WinMaintenance_{0}_{1}" -f $PID, ([guid]::NewGuid().ToString('N').Substring(0, 8)))
                New-Item -Path $ctx.WorkDir -ItemType Directory -Force | Out-Null
                $ctx.CancelFile = Join-Path $ctx.WorkDir 'cancel.flag'
                $ctx.PauseFile = Join-Path $ctx.WorkDir 'pause.flag'
                $script:CurrentCtx = $ctx
                $ctx.Token = $script:Cts.Token
                $sync = [hashtable]::Synchronized(@{})
                $sync.LogQueue = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
                $sync.ResultQueue = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
                $script:Sync = $sync

                $startBtn.IsEnabled = $false; $btnOpenReport.IsEnabled = $false; $btnOpenFolder.IsEnabled = $false
                $pauseBtn.IsEnabled = $true
                $stopBtn.IsEnabled = $true
                $mainProgress.Value = 0
                $progressPercent.Text = '0%'

                # Run in a background PowerShell so UI stays responsive
                $modulePath = Join-Path $script:ModuleRoot 'WinMaintenance.psd1'
                $opts = @{ DryRun = $ctx.DryRun; DismLogsChoice = $ctx.DismLogsChoice; BackupRoot = $ctx.BackupRoot
                    WorkDir = $ctx.WorkDir; CancelFile = $ctx.CancelFile; PauseFile = $ctx.PauseFile 
                }
                $ps = [PowerShell]::Create().AddScript({
                        param($modulePath, $names, $opts, $token, $sync)
                        Import-Module $modulePath -Force
                        $ctx = New-TaskContext -Property $opts          # built in THIS runspace
                        $ctx.Token = $token
                        $ctx.OnLog = { param($m, $l) $sync.LogQueue.Enqueue([pscustomobject]@{ Msg = $m; Level = $l }) }.GetNewClosure()
                        $ctx.OnTaskProgress = { param($r) $sync.ResultQueue.Enqueue([pscustomobject]@{ Name = $r.Name; Status = $r.Status; Message = $r.Message }) }.GetNewClosure()
                        $tasks = @(Get-MaintenanceTask | Where-Object { $_.Name -in $names })
                        $null = Invoke-MaintenanceRun -Tasks $tasks -Context $ctx
                    }).AddArgument($modulePath).AddArgument($selected).AddArgument($opts).AddArgument($script:Cts.Token).AddArgument($sync)

                $script:RunnerPowerShell = $ps
                $script:RunnerHandle = $ps.BeginInvoke()

                # Poll for completion
                $script:IsRunning = $true
                $script:PollTimer = [System.Windows.Threading.DispatcherTimer]::new()
                $script:PollTimer.Interval = [TimeSpan]::FromSeconds(1)
                $script:PollTimer.Add_Tick({
                        if (-not $script:RunnerHandle.IsCompleted) { return }
                        $script:PollTimer.Stop()
                        & $drainQueues                                   # final flush
                        try {
                            $null = $script:RunnerPowerShell.EndInvoke($script:RunnerHandle)
                            foreach ($err in $script:RunnerPowerShell.Streams.Error) { $appendLog.Invoke($err.ToString(), 'ERROR') }
                        }
                        catch { $appendLog.Invoke("Runner failed: $($_.Exception.Message)", 'ERROR') }
                        finally { try { $script:RunnerPowerShell.Dispose() } catch { } }
                        $script:IsRunning = $false
                        $startBtn.IsEnabled = $true; $pauseBtn.IsEnabled = $false; $stopBtn.IsEnabled = $false
                        ; $btnOpenReport.IsEnabled = $true; $btnOpenFolder.IsEnabled = $true
                        $pauseBtn.Content = 'PAUSE'
                        $mainProgress.Value = 100; $progressPercent.Text = '100%'; $currentTask.Text = 'Completed.'
                        $appendLog.Invoke('Maintenance finished.', 'INFO')
                    })
                $script:PollTimer.Start()
            })

        # --- PAUSE ---
        $pauseBtn.Add_Click({
                if (-not $script:CurrentCtx) { return }
                $pf = $script:CurrentCtx.PauseFile
                if (Test-Path $pf) {
                    Remove-Item $pf -Force -ErrorAction SilentlyContinue
                    $pauseBtn.Content = 'PAUSE'
                    $appendLog.Invoke('Resumed.', 'INFO')
                }
                else {
                    New-Item $pf -ItemType File -Force | Out-Null
                    $pauseBtn.Content = 'RESUME'
                    $appendLog.Invoke('Paused (between tasks).', 'INFO')
                }
            })

        # --- STOP ---
        $stopBtn.Add_Click({
                try { $script:Cts.Cancel() } catch { }
                if ($script:CurrentCtx) { New-Item -Path $script:CurrentCtx.CancelFile -ItemType File -Force | Out-Null }
                $appendLog.Invoke('Cancellation requested.', 'WARN')
            })

        # --- CLOSING ---
        $window.Add_Closing({
                $e = $args[1]
                if ($script:IsRunning) {
                    $res = [System.Windows.MessageBox]::Show('Maintenance is still running. Cancel and exit?', 'Confirm', 'YesNo', 'Warning')
                    if ($res -ne 'Yes') { $e.Cancel = $true; return }
                    try { $script:Cts.Cancel() } catch { }
                    if ($script:CurrentCtx) { New-Item -Path $script:CurrentCtx.CancelFile -ItemType File -Force | Out-Null }
                    try { [void]$script:RunnerHandle.AsyncWaitHandle.WaitOne(15000) } catch { }   # let jobs kill child processes
                }
                foreach ($t in @($timer, $drain, $script:PollTimer)) { if ($t) { try { $t.Stop() } catch { } } }
            })

        $window.ShowDialog() | Out-Null
    }
    finally {
        foreach ($c in @($script:CpuCounter, $script:MemCounter)) { if ($c) { try { $c.Dispose() } catch { } } }
        if ($script:InstanceMutex) {
            try { $script:InstanceMutex.ReleaseMutex() } catch { }
            $script:InstanceMutex.Dispose(); $script:InstanceMutex = $null
        }
    }
}
