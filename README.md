# WinMaintenance 2.x

Modular, testable, cancellable Windows maintenance suite — WPF front end over a task registry and a job-based execution engine.

---

## Features

- **Task registry** — 11 built-in tasks; register/unregister your own at runtime.
- **Dry Run by default** — every built-in task simulates unless Live Mode is explicitly selected.
- **Real cancellation** — `CancellationTokenSource` + a per-run flag file; external tools are killed **by process tree** (`taskkill /T /F`), not just the parent.
- **Select all / none** (Select all skips destructive tasks), **Open report / Open folder**, and a saved **theme** preference.
- **Headless entry point** — `Invoke-WinMaintenance` for scheduled tasks.
- **Ordering** — sequential tasks run by `Order`; tasks with missing tools are `Skipped`.
- **Enforced timeouts** — one source of truth (`MaintenanceTask.TimeoutSeconds`), applied to both parallel and sequential lanes.
- **Per-run isolation** — markers, logs and progress files live in a unique `WorkDir`, never in shared `%TEMP%` root.
- **Preflight** — elevation, required tools, free space, battery, edition, SSD detection; non-elevated admin tasks are recorded as `Skipped`, not silently failed.
- **Reports** — timestamped HTML + JSON, a guarded `Rollback.ps1`, and a `Logs` copy that survives `WorkDir` purging.
- **Live UI** — weighted overall progress, ETA, per-task bars fed from progress files, log streaming, light/dark themes (persisted), single-instance mutex.
- **Pester tests** including job-init coverage, live external-tool exit codes, and cancel-mid-run.

---

## Requirements

| | |
|---|---|
| OS | Windows (`$env:OS -eq 'Windows_NT'`) |
| PowerShell | 5.1 (Desktop) or 7.x (Core) **on Windows** |
| UI thread | **STA** — WPF will not load on MTA |
| Privileges | Administrator for 10 of 11 tasks; `Clean Temporary Files` runs unelevated |
| Dev only | Pester 5/6, PSScriptAnalyzer |

`CompatiblePSEditions = @('Desktop','Core')` is honest **only for Windows**. WPF/WinForms do not exist on Linux/macOS Core.

---

## Layout

```
WinMaintenance/
├── WinMaintenance.psd1                  # manifest
├── WinMaintenance.psm1                  # classes + module init (classes MUST live here)
├── dev.ps1                              # fresh-process test + smoke + analyzer gate
├── PSScriptAnalyzerSettings.psd1        # analyzer rules/exclusions
├── smoke-dry.ps1                        # headless dry run
├── smoke-live.ps1                       # headless live run (safe tasks only)
├── Launch-WinMaintenance.cmd
├── LICENSE
├── README.md 
├── Public/
│   ├── Invoke-WinMaintenance.ps1
│   └── Start-WinMaintenance.ps1         # WPF entry point
├── Private/
│   ├── Helpers.ps1                      # logging, tool runner, process-tree kill, DISM exit mapping
│   ├── Preflight.ps1                    # environment checks + SSD detection (memoized)
│   ├── Reporting.ps1                    # HTML / JSON / Rollback.ps1
│   └── Runner.ps1                       # job init generator, parallel + sequential, orchestration
├── Tasks/
│   ├── TaskRegistry.ps1                 # Register / Unregister / Get
│   └── SystemTasks.ps1                  # the 11 built-ins
├── UI/MainWindow.xaml
└── Tests/
    ├── Classes.Tests.ps1
    ├── Clean.TempFiles.Tests.ps1
    ├── Runner.Tests.ps1
    └── Runner.Advanced.Tests.ps1
```

---

## Quick start

```powershell
# 1. Bootstrap (once, on a clean tree) — standalone script, not a module command
& .\tools\New-WinMaintenanceWorkspace.ps1 -Root 'C:\Tools\WinMaintenance'  #Only for a new tree, "make sure `Tools\` exists

# 2. Import
Import-Module .\WinMaintenance.psd1 -Force

# 3. Launch (elevates itself via UAC if needed)
Start-WinMaintenance
```

If your host is MTA, launch the UI explicitly on STA:

```powershell
powershell.exe -STA -NoProfile -Command "Import-Module .\WinMaintenance.psd1; Start-WinMaintenance"
```
### Launching
- Double-click `Launch-WinMaintenance.cmd` (accept the UAC prompt). Don't double-click the `.ps1` files.
- `Launch-WinMaintenance.cmd` starts PowerShell 7 (`pwsh.exe`). For Windows PowerShell 5.1, change `pwsh.exe` to `powershell.exe`.

### User data
`%LOCALAPPDATA%\WinMaintenance\selection.json` (ticked tasks, written on Start) and `settings.json` (theme). Delete either to reset.

### Exported functions

| Function | Purpose |
|---|---|
| `Start-WinMaintenance` | WPF front end |
| `Get-MaintenanceTask` | List tasks, or fetch one by name |
| `Register-MaintenanceTask` | Add a task |
| `Unregister-MaintenanceTask` | Remove a task (used by test cleanup) |
| `Invoke-MaintenanceRun` | Headless execution |
| `Invoke-WinMaintenance` | Headless, scheduled-task-friendly entry point: `-TaskName`, `-Live`, `-AllowDestructive`, `-BackupRoot`, `-DismLogs`, `-TempMinAgeHours` |
| `New-TaskContext` | Builds a `[TaskContext]` inside the caller's runspace (used by the UI worker) |

---

## Headless usage

`using module` is required for the class types — a plain `Import-Module` does **not** expose them as type accelerators in the caller's scope.

```powershell
using module .\WinMaintenance.psd1

$ctx = [TaskContext]::new()
$ctx.DryRun     = $true
$ctx.BackupRoot = Join-Path $env:TEMP 'WM_Run'
$ctx.Token      = [System.Threading.CancellationToken]::None
$ctx.OnLog      = [scriptblock]::Create('param($m,$l) Write-Host "[$l] $m"')   # UNBOUND — safe

$results = Invoke-MaintenanceRun -Tasks @(Get-MaintenanceTask | Where-Object DefaultEnabled) -Context $ctx
$results.GetEnumerator() | Sort-Object Key |
    ForEach-Object { '{0,-28} {1,-10} {2}' -f $_.Key, $_.Value.Status, $_.Value.Message }
```

`WorkDir`, `CancelFile` and `PauseFile` are auto-created under `%TEMP%\WinMaintenance_<pid>_<hex>` if you don't set them. Pre-set them if you want to drive cancellation from outside.

**Never put `BackupRoot` under `%TEMP%` for live runs** unless the cleanup exclusions are in place — the TEMP task will otherwise delete your reports.

`Invoke-WinMaintenance `                                                      # dry run of the default tasks
Invoke-WinMaintenance -TaskName 'Clean Temporary Files' -Live -TempMinAgeHours 24
- This needs no using module. In Live mode, destructive tasks are dropped with a warning unless you pass -AllowDestructive.

---

## Task catalogue

| Task | Admin | Destructive | Restore pt | Default | Order | Weight | Timeout | Free GB | Tool | Lane |
|---|:--:|:--:|:--:|:--:|--:|--:|--:|--:|---|---|
| Export Registry | ✓ | | | ✓ | 100 | 5 | 300 | 1 | reg.exe | parallel |
| Clean Temporary Files | | | | ✓ | 100 | 15 | 600 | | | parallel |
| Clean Recycle Bin | ✓ | | | ✓ | 100 | 10 | 300 | | | parallel |
| Clean Prefetch | ✓ | | | ✓ | 100 | 5 | 120 | | | parallel |
| Stop/Start System Services | ✓ | | | ✓ | 10 | 10 | 300 | | | sequential |
| DISM Cleanup | ✓ | | ✓ | ✓ | 20 | 35 | 1800 | 5 | dism.exe | sequential |
| Run SFC | ✓ | | ✓ | ✓ | 30 | 25 | 1200 | 2 | sfc.exe | sequential |
| Clean WinSxS Components | ✓ | ✓ | (implied) | | 40 | 30 | 2400 | 5 | dism.exe | sequential |
| Reset System Permissions | ✓ | ✓ | (implied) | | 50 | 10 | 1800 | 1 | icacls.exe | sequential |
| Manage DISM Logs | ✓ | | | | 100 | 5 | 60 | | | parallel |
| Schedule CHKDSK on Restart | ✓ | | | | 100 | 5 | 60 | | chkntfs.exe | parallel |

`Order` sorts the sequential lane (ties by name), so DISM runs before SFC. A task with a missing `RequiredTools` entry is `Skipped`, not failed. In the UI, Manage DISM Logs is only toggleable while the DISM Logs combo is not `Skip`.

`Weight` drives overall progress and ETA. `TimeoutSeconds` is the single source of truth — tasks pass `$ctx.TimeoutSeconds` to the tool runner rather than hard-coding their own.

---

## Safety — read before running Live

> **Test destructive tasks on a disposable VM. Not on your daily driver.**

- **Reset System Permissions** — marked `Destructive` (confirmation + restore point). It saves ACLs with `icacls /save` first, refuses to reset if that backup is missing, and emits an `icacls /restore` rollback hint. `icacls %windir% /reset /t` can still break servicing and Store apps. Test the save/restore pair on a scratch folder, and run it on a disposable VM before trusting it. Consider removing the task.
- **Clean WinSxS Components** — `/ResetBase` is **irreversible**. Windows Update repopulates components on the next check, but you cannot uninstall existing updates afterwards.
- **Manage DISM Logs → Delete** — CBS history is what SFC diagnostics rely on, so Delete first copies each log to `DismLogs_BeforeDelete\` in the backup folder and removes a file only if its copy succeeded. The confirmation dialog mentions it.
- **Clean Prefetch** — pointless on SSD and automatically `Skipped` when one is detected.
- **Stop/Start System Services** — running dependents are captured and restarted after the parent. The task is `Skipped` while `TrustedInstaller` or `TiWorker` is running, so it won't interrupt a servicing operation.
- **Restore points** — attempted for a Live run when a selected task is `Destructive` or `RequiresRestorePoint` (SFC, DISM). The UI confirmation tells you beforehand if one can't be created (disabled by policy, server OS, or the 24 h throttle). If it fails anyway, a `Skipped` `RestorePoint` result appears in the report. On PowerShell 7 it falls back to `powershell.exe`. Note that it can't detect System Restore being off for the system drive specifically.
- **Rollback.ps1** — requires typing `YES` before executing. It can contain a `reg import` of an entire HKLM\SOFTWARE hive.

---

## Architecture and invariants

These are the rules the codebase depends on. Breaking one produces a failure that looks unrelated.

## Theming

Two themes, **Light** (default) and **Dark**, switched live from the Theme combo.

### How it works
- Every colour in `MainWindow.xaml` is a `{DynamicResource ...}` brush key. The XAML ships the **Light** palette as the defaults.
- `$themes` in `Start-WinMaintenance.ps1` holds both palettes as `key -> '#RRGGBB'` tables. `$applyTheme` builds a new `SolidColorBrush` for each key and assigns it into `$window.Resources[$key]`. WPF re-resolves every `DynamicResource` automatically, so nothing else is touched.
- The choice is saved to `%LOCALAPPDATA%\WinMaintenance\settings.json` (`{"theme":"Dark"}`) on change and restored at startup. A missing or corrupt file means Light.

### Palette keys (18)
| Group | Keys |
|---|---|
| Surfaces | `WindowBgBrush`, `CardBgBrush`, `SubCardBgBrush`, `HeaderBgBrush`, `LogBgBrush` |
| Text | `TextPrimaryBrush`, `TextSecondaryBrush`, `LogTextBrush`, `TitleAccentBrush` |
| Accents | `PrimaryAccentBrush`, `SecondaryAccentBrush`, `SecondaryTintBrush`, `BorderBrushNormal` |
| Progress | `ProgressTrackBrush`, `ProgressFillBrush` |
| Toggle switch | `SwitchOffTrackBrush`, `SwitchOnTrackBrush`, `SwitchThumbBrush` |

### Rules
- **Never assign `.Background` / `.Foreground` in code.** A local value overrides the `DynamicResource` binding and that element stops following the theme.
- New XAML must use `{DynamicResource ...}`, not `StaticResource` and not literal colours, for anything that should change with the theme.
- The palette exists in two places: the XAML defaults (Light) and `$themes`. Keep `$themes.Light` identical to the XAML. A key missing from `$themes.Dark` silently keeps its Light colour.
- `ComboBox` and `ComboBoxItem` have custom templates, because the stock popup ignores brushes. If you add another stock control that looks wrong in Dark (menus, tooltips, scrollbars), it needs the same treatment.

### Intentionally not themed
Semantic colours stay fixed in both themes: the Dry Run LED (`#FACC15`), the Live LED (`#EF4444`), the idle LED grey, the Start/Pause/Stop button colours, the red name for destructive tasks, and the per-task status dot colours (green, orange, purple, red, dark red, grey).

### Limits
- The switcher is binary: `Dark`, or else `Light`. A third theme needs `$applyTheme` and the restore code changed to work by name, not by a Dark/not-Dark flag.
- The Windows title bar stays light, since it is drawn by Windows and not WPF. Tooltips and scrollbars use the system look.

### Classes and runspaces
- Classes live at the **top level of the `.psm1`** so `using module` exports them.
- The UI passes plain values (`$opts`, the cancellation token, the sync object) to the worker, and the worker builds its own context with `New-TaskContext` after importing the module. Do not hand a UI-built `[TaskContext]` to another runspace. The shipped code doesn't rely on cross-runspace type binding, even if it happens to work on a given build.
- **Restart the PowerShell session after editing classes.** `Import-Module -Force` will keep serving the old type.

### UI threading
- **Never pass a UI-bound scriptblock across runspaces.** Bound scriptblocks carry runspace affinity; invoking them from another runspace corrupts session state and can hard-crash the process.
- Callbacks are created **inside the worker script** and push onto **synchronized `ConcurrentQueue`s**. A UI `DispatcherTimer` drains them. That's the whole cross-thread contract.
- Anything shared between event handlers is `$script:`-scoped. Handler-locals die when the handler returns.
- `ShowDialog()` (not `Show()`) keeps the function scope alive so handlers can resolve `$window`, `$appendLog`, etc.

### Jobs
- Both lanes execute through `Start-Job` (separate processes) so a crashing task cannot take down the UI, and timeout/cancel enforcement is uniform.
- Job helpers are **generated from the real function definitions** by `Get-JobInitScript`. Never hand-maintain a duplicate helper block — it drifts and tasks fail with `CommandNotFoundException`.
- `$ErrorActionPreference = 'Stop'` and `Set-StrictMode -Version Latest` are set in the job init too, so parallel and sequential share error semantics.
- Job output is **deserialized**: a returned hashtable arrives as a `PSObject`. `ConvertTo-TaskResult` normalizes it; nested artifacts are handled explicitly.

### StrictMode traps (all hit in production, all fixed)
| Trap | Symptom | Rule |
|---|---|---|
| Empty array unrolls to `$null` | `.Count` on null throws | Return the array plainly and wrap the **callers** in `@()`. Don't also use `return ,@(...)`:    together they nest the array (this produced `"preflight": [""]`) |
| `Start-Process -PassThru` exit code | `ExitCode` is empty after the process ends (`reg.exe export failed (exit )`) | `$null = $p.Handle` right after starting; `$p.Refresh()` before reading; throw if still `$null` |
| `Measure-Object -Sum` on `TimeSpan` | "Input object is not numeric" | Capture real start/end times |
| `Measure-Object … .Sum` on empty input | "property 'Sum' cannot be found" | Accumulate with a loop |
| Reading an unset variable | "cannot be retrieved because it has not been set" | Initialize every `$script:` var up front |
| Probing an unknown property | "property 'x' cannot be found" | `try { $o.x } catch { $null }` |
| Class method `= ''` defaults | "Cannot find an overload … argument count 1" | Declare explicit overloads |

### Cancellation and timeouts
- Parent cancels the CTS **and** writes `cancel.flag` into `WorkDir`.
- The tool runner polls the flag every 500 ms and kills the **process tree**.
- Jobs get a grace period (`Wait-Job -Timeout`) to kill their own children before `Stop-Job` hard-kills them.
- The tool's internal deadline fires slightly before the runner's, so the tool cleans up first.
- Tasks that never started are recorded as `Cancelled — Not started`, so the report and UI are complete.

### Dry Run is a per-task contract
The runner **cannot** force dry-run on a task that ignores `$ctx.DryRun`. Every built-in checks it. **Extension authors must too** — otherwise a "dry run" executes live.

---

## Extending

```powershell
Register-MaintenanceTask -Name 'My Task' -Description 'Does X' `
    -RequiresAdmin $false -Destructive $false -DefaultEnabled $false `
    -Weight 10 -TimeoutSeconds 60 -Order 100 -RequiredFreeGB 0 -RequiresRestorePoint $false -Tags @('parallel') `
    -RequiredTools @('tool.exe') -Execute {
    param($ctx)

    if ($ctx.DryRun) { return @{ Status='Simulated'; Message='Would do X' } }

    Write-TaskLog $ctx 'Starting X'
    # honour cancellation in every loop
    if ($ctx.CancelFile -and (Test-Path $ctx.CancelFile)) { throw 'Cancelled' }

    $exit = Invoke-ExternalToolWithCancel -FilePath 'tool.exe' -Arguments @('/x') `
            -CancelFile $ctx.CancelFile -TimeoutSeconds $ctx.TimeoutSeconds -LogFile $ctx.LogFile
    if ($exit -ne 0) { throw "tool.exe exited $exit" }

    Write-TaskProgress $ctx 100 'done'
    return @{ Status='Completed'; Message='Did X'; FreedBytes=0; FilesRemoved=0
              Artifacts = @{ RollbackHint = '# how to undo this' } }
}
```

**Contract:**
- Exactly one of `parallel` / `sequential` in `-Tags`.
- Return `Status` ∈ `Completed | Simulated | Cancelled | Skipped | ERROR`. Unknown values are mapped to `ERROR`.
- Only helpers listed in `$script:JobHelperNames` exist inside the job. Anything else must be self-contained in the scriptblock.
- `RollbackHint` must be **valid PowerShell or a `#` comment** — it is written into a `.ps1` that people will run.
- Clean up with `Unregister-MaintenanceTask` in test `AfterAll` blocks; the registry is session-wide and leaks between tests otherwise.
- `-RequiresRestorePoint $true` for tasks that modify system files. `Destructive` already implies it. Don't use a `'destructive'` tag; the property is the source of truth.
- `$ctx` is a plain hashtable inside the job. Check optional keys with `ContainsKey` (e.g. `TempMinAgeHours`).

---

## Reports and artifacts

Written to `BackupRoot`:

| File | Contents |
|---|---|
| `Maintenance_<stamp>.html` | Human report: mode, duration, disk freed, uptime, preflight warnings, per-task status/duration/freed/warnings/artifacts |
| `Maintenance_<stamp>.json` | Same data, `winmaintenance/2.0` schema, for automation |
| `Rollback.ps1` | Guarded undo script (`YES` prompt); registry import, service hints, comment-only notes for irreversible operations |
| `Logs/` | Copy of per-task logs, preserved after `WorkDir` is purged |

`WorkDir` (`%TEMP%\WinMaintenance_<pid>_<hex>`) holds `cancel.flag`, `pause.flag`, `MaintLog_*`, `MaintProg_*` and `MaintProg_*`. Raw `.stdout`/`.stderr` captures are folded into the task log, then deleted. Old work dirs (>24 h) are purged on the next run.

- BackupRoot can contain RegistryBackup.reg, WindowsAcl.bak, DismLogs\ and DismLogs_BeforeDelete\, and that the JSON is written without a BOM.

- External tool output is folded into the task log with BOM/UTF-16 detection, so `sfc.exe` output is readable rather than mojibake.

---

## Development

```powershell
# Full gate: fresh-process tests + dry smoke + analyzer
pwsh -NoProfile -File .\dev.ps1
```

`dev.ps1` runs each stage in a **fresh process** because class changes don't reload via `-Force`. It fails the run on any Error-severity analyzer finding.

Interactive work:
```powershell
$root = '.\Win-Maintenance'
Import-Module (Join-Path $root 'WinMaintenance.psd1') -Force
(Get-MaintenanceTask).Count      # 11 — doubles as a test-pollution canary
```

### Tests

```powershell
Invoke-Pester .\Tests -Output Detailed
```

| File | Covers |
|---|---|
| `Classes.Tests` | `TaskResult` factories, registry integrity |
| `Clean.TempFiles.Tests` | Dry-run shape; scoped live delete |
| `Runner.Tests` | Full parallel job path incl. report generation |
| `Runner.Advanced.Tests` | Sequential lane, cancellation, timeout enforcement, legacy result mapping, `Rollback.ps1` parseability, **job-init command coverage**, **live external-tool exit code**, **cancel mid-run** |

The job-init coverage test walks every task's AST for `CommandAst` and asserts each command resolves in the generated job environment. It exists because a missing helper once made DISM fail only on live runs.

### Smoke scripts

- `smoke-dry.ps1` — headless dry run; asserts a clean registry, prints task table, work-dir paths, artifacts, and parses `Rollback.ps1`.
- `smoke-live.ps1` — **safe tasks only** (Clean Temp + Export Registry), `BackupRoot` deliberately contains spaces to prove argument quoting. Run elevated:

```powershell
Start-Process pwsh -Verb RunAs -ArgumentList @(
    '-NoProfile','-ExecutionPolicy','Bypass','-NoExit','-File', (Join-Path $root 'smoke-live.ps1'))
```

---

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Scaffolding text on `Import-Module` | Scaffolder is dot-sourced by the `.psm1` | Remove the dot-source and its exports; run it standalone |
| Elevated window flashes and closes | Non-interactive relaunch swallows the error | Run a diagnostic with `-NoExit` + `try/catch` + `Read-Host` |
| `Unable to find type [TaskContext]` in a child scope | Module classes aren't type accelerators after plain `Import-Module` | Probe inside module scope: `& $mod { ... }` |
| UI opens but log/bars never move | Cross-runspace callbacks not applied | Use the synchronized-queue + drain-timer pattern |
| `The variable '$script:X' cannot be retrieved` | StrictMode read of an unset variable | Initialize all `$script:` vars at function top |
| `property 'name'/'Properties' cannot be found` | Malformed/legacy `selection.json` under StrictMode | `try { $entry.name } catch { $null }` |
| `Brushes does not contain 'FromRgb'` | `Brushes` is a static property bag | `[SolidColorBrush]::new([ColorConverter]::ConvertFromString('#RRGGBB'))` |
| `Cannot convert Color to Brush` | `ColorConverter` returns a `Color` | Wrap in `SolidColorBrush` |
| Dark theme does nothing | a `.Background/.Foreground` assigned in code, or StaticResource/a literal colour in XAML, Root `<Grid Background=...>` paints over the window | Put the background on `<Window>`, not the Grid |
| Options row overlaps | Grid uses more columns than it defines | Column definitions must match the highest `Grid.Column` used |
| Parse error at a `-join "`n"` line | Backtick eaten during paste | Use `[string]::Join([Environment]::NewLine, …)` or `-f` |
| Silent parse failure | Trailing whitespace after a line-continuation backtick | Backtick must be the **last character** on the line |
| `Duplicate keys … in hash literals` | Repeated key in a hashtable literal | Keys must be unique, ordered or not |
| Mojibake in messages on 5.1 | File saved UTF-8 **without** BOM | Save `.ps1` as UTF-8 **with BOM** for 5.1 |
| Test tasks (`Syn*`) appear in the UI | Pester polluted the session registry | `AfterAll { Unregister-MaintenanceTask … }`; run smoke in a fresh process |
| `reg.exe export failed (exit )` though the log says success | Empty `ExitCode` from `Start-Process -PassThru` | `$null = $p.Handle` after start; `Refresh()` before reading |
| ComboBox popup stays light in dark theme | Stock template ignores brushes | Use the themed `ComboBox`/`ComboBoxItem` styles in `MainWindow.xaml` |

Useful probes:

```powershell
# Is the UI patch set present?
Select-String -Path .\Public\Start-WinMaintenance.ps1 -Pattern 'InstanceMutex','script:Sync','RunWeights','CurrentCtx' -Quiet

# Do job helpers resolve?
& (Get-Module WinMaintenance) {
    foreach ($n in $script:JobHelperNames) {
        '{0,-30} {1}' -f $n, ([bool](Get-Command $n -ErrorAction SilentlyContinue))
    }
}

# Trailing-whitespace continuations
Get-ChildItem . -Recurse -Include *.ps1,*.psm1 | ForEach-Object {
    $f = $_.FullName; $n = 0
    foreach ($line in Get-Content $f) { $n++; if ($line -match '`[ \t]+$') { "BAD: ${f}:$n" } }
}
```

---

## Performance notes

Measured on a real box (234 MB HKLM\SOFTWARE, ~470 MB TEMP):

| Task | Duration | Note |
|---|--:|---|
| Export Registry |~~| `reg.exe` writing 234 MB — disk-bound, no software fix |
| Clean Temporary Files | ~~ | Was three full recursive `%TEMP%` walks; now measures per item at delete time |

- Wall time ≈ **max** of parallel durations, not the sum. Verify against `durationSec` in the JSON before assuming serialization.
- `Test-SsdDetected` is **memoized per session**; it was previously called three times per run and dominated preflight.
- Concurrency is capped rather than set to `ProcessorCount` — one PowerShell process per tiny task is wasteful.

---

## Known limitations

- **Pause is between tasks only.** A running `sfc`/`dism` cannot be paused. The button says so.
- **Dry Run is not enforced by the runner** — it's a per-task contract.
- Free-space thresholds are per-task estimates (`RequiredFreeGB`), not measurements.
- Progress for SFC/DISM is start/finish only — those tools expose no meaningful percentage.
- The Windows title bar stays light in dark theme (needs `DwmSetWindowAttribute`); tooltips and scrollbars use the system look.
- `TempMinAgeHours` is available headless only; the UI has no control for it.
- Restore-point pre-check can't see System Restore being disabled for the system drive specifically.

## Roadmap

- Name-based theme switching (3+ themes), dark title bar (DWM), themed tooltips/scrollbars.
- UI control for `TempMinAgeHours`; persist the DISM Logs choice in `settings.json`.
- Real pause: suspend the running tool's process tree.
- Pester tests for the newer behaviour: `Order` sorting, missing-tool `Skipped`, `Invoke-WinMaintenance` dry run, DISM-Delete archive-first.
- A `Register-ScheduledTask` wrapper around `Invoke-WinMaintenance`.
