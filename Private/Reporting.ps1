# Private/Reporting.ps1 — HTML + JSON + rollback sidecar.

function Convert-TaskResultsToReport {
    param(
        [hashtable] $Results,           # name -> TaskResult
        [datetime]  $StartTime,
        [datetime]  $EndTime,
        [bool]      $DryRun,
        [bool]      $SsdDetected,
        [string[]]  $PreflightIssues = @()
    )
    $dur = $EndTime - $StartTime
    $totalFreed = 0
    foreach ($r in $Results.Values) { $totalFreed += $r.FreedBytes }

    $uptimeStr = ''
    try {
        $lastBoot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
        $sp = (Get-Date) - $lastBoot
        $uptimeStr = "$($sp.Days)d $($sp.Hours)h $($sp.Minutes)m"
    }
    catch { }

    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine('<!DOCTYPE html><html><head><meta charset="utf-8"><title>Maintenance Report</title>')
    [void]$sb.AppendLine(@'
<style>
 body{font-family:Segoe UI,Arial,sans-serif;margin:24px;color:#222}
 h1{color:#0066cc}
 .summary{background:#e3f2fd;padding:14px;border-radius:6px;margin-bottom:18px}
 table{border-collapse:collapse;width:100%}
 th,td{border:1px solid #ddd;padding:8px;vertical-align:top;font-size:13px}
 th{background:#f2f2f2;text-align:left}
 tr:nth-child(even){background:#fafafa}
 .Completed{color:#2e7d32}.Simulated{color:#ef6c00}
 .Skipped{color:#6a1b9a}.Cancelled{color:#b71c1c}.ERROR{color:#c62828;font-weight:bold}
</style></head><body>
'@)
    [void]$sb.AppendLine('<h1>Windows Maintenance Report</h1>')
    [void]$sb.AppendLine('<div class="summary">')
    [void]$sb.AppendLine(("<p><b>Date:</b> {0}</p>" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')))
    [void]$sb.AppendLine(("<p><b>Mode:</b> {0}</p>" -f $(if ($DryRun) { 'DRY RUN' } else { 'LIVE' })))
    $durStr = if ($dur.Days -gt 0) { '{0}d {1:hh\:mm\:ss}' -f $dur.Days, $dur } else { '{0:hh\:mm\:ss}' -f $dur }
    [void]$sb.AppendLine(("<p><b>Duration:</b> {0}</p>" -f $durStr))
    [void]$sb.AppendLine(("<p><b>Disk freed:</b> {0:N2} GB</p>" -f ($totalFreed / 1GB)))
    [void]$sb.AppendLine(("<p><b>SSD detected:</b> {0}</p>" -f $SsdDetected))
    if ($uptimeStr) { [void]$sb.AppendLine(("<p><b>System uptime:</b> {0}</p>" -f $uptimeStr)) }
    if ($PreflightIssues -and $PreflightIssues.Count -gt 0) {
        [void]$sb.AppendLine('<p><b>Preflight warnings:</b></p><ul>')
        foreach ($i in $PreflightIssues) { [void]$sb.AppendLine(('<li>{0}</li>' -f (ConvertTo-HtmlSafe $i))) }
        [void]$sb.AppendLine('</ul>')
    }
    [void]$sb.AppendLine('</div>')

    [void]$sb.AppendLine('<h2>Task results</h2><table>')
    [void]$sb.AppendLine('<tr><th>Task</th><th>Status</th><th>Message</th><th>Duration</th><th>Freed</th><th>Warnings</th><th>Artifacts</th></tr>')
    foreach ($kv in $Results.GetEnumerator() | Sort-Object Key) {
        $r = $kv.Value
        $d = $r.Duration
        $durTask = if ($d.Days -gt 0) { '{0}d {1:hh\:mm\:ss}' -f $d.Days, $d } else { '{0:hh\:mm\:ss}' -f $d }
        $warnHtml = if ($r.Warnings -and $r.Warnings.Count) { ConvertTo-HtmlSafe ($r.Warnings -join '; ') } else { '' }
        $artHtml = ''
        if ($r.Artifacts -and $r.Artifacts.Count) {
            $artHtml = ConvertTo-HtmlSafe (($r.Artifacts.GetEnumerator() | ForEach-Object {
                        $v = if ($_.Value -is [string]) { $_.Value } else { ($_.Value | ConvertTo-Json -Compress -Depth 4) }
                        "$($_.Key)=$v"
                    }) -join '; ')
        }
        [void]$sb.AppendLine(('<tr><td>{0}</td><td class="{1}">{1}</td><td>{2}</td><td>{3}</td><td>{4:N2} MB</td><td>{5}</td><td>{6}</td></tr>' -f `
                (ConvertTo-HtmlSafe $r.Name),
                (ConvertTo-HtmlSafe $r.Status),
                (ConvertTo-HtmlSafe $r.Message),
                $durTask,
                ($r.FreedBytes / 1MB),
                $warnHtml,
                $artHtml))
    }
    [void]$sb.AppendLine('</table>')

    if ($DryRun) {
        [void]$sb.AppendLine('<p style="margin-top:24px;color:#ef6c00"><b>Note:</b> this was a DRY RUN — no changes were made.</p>')
    }

    [void]$sb.AppendLine('</body></html>')
    return $sb.ToString()
}

function Export-MaintenanceArtifacts {
    param(
        [string]    $BackupRoot,
        [hashtable] $Results,
        [datetime]  $StartTime,
        [datetime]  $EndTime,
        [bool]      $DryRun,
        [string[]]  $PreflightIssues = @()
    )
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $base = if ($DryRun) { "Maintenance_DryRun_$stamp" } else { "Maintenance_$stamp" }
    $htmlPath = Join-Path $BackupRoot "$base.html"
    $jsonPath = Join-Path $BackupRoot "$base.json"

    $ssd = Test-SsdDetected
    $html = Convert-TaskResultsToReport -Results $Results -StartTime $StartTime -EndTime $EndTime `
        -DryRun $DryRun -SsdDetected $ssd -PreflightIssues $PreflightIssues
    $html | Out-File -FilePath $htmlPath -Encoding UTF8

    # JSON sidecar for automation
    $json = [ordered]@{
        schema      = 'winmaintenance/2.0'
        generatedAt = (Get-Date).ToString('o')
        mode        = if ($DryRun) { 'dryrun' } else { 'live' }
        startedAt   = $StartTime.ToString('o')
        endedAt     = $EndTime.ToString('o')
        durationSec = [Math]::Round(($EndTime - $StartTime).TotalSeconds, 1)
        ssdDetected = $ssd
        preflight   = @($PreflightIssues)
        tasks       = @()
    }
    foreach ($kv in $Results.GetEnumerator() | Sort-Object Key) {
        $r = $kv.Value
        $json.tasks += [ordered]@{
            name         = $r.Name
            status       = $r.Status
            success      = $r.Success
            message      = $r.Message
            freedBytes   = $r.FreedBytes
            filesRemoved = $r.FilesRemoved
            durationSec  = [Math]::Round($r.Duration.TotalSeconds, 1)
            warnings     = @($r.Warnings)
            artifacts    = $r.Artifacts
        }
    }
    [IO.File]::WriteAllText($jsonPath, ($json | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))

    return [PSCustomObject]@{
        HtmlPath = $htmlPath
        JsonPath = $jsonPath
    }
}

function Export-RollbackPlan {
    param(
        [string]    $BackupRoot,
        [hashtable] $Results,
        [string]    $RegistryBackupPath
    )
    $plan = [System.Text.StringBuilder]::new()
    [void]$plan.AppendLine('# WinMaintenance Rollback Plan')
    [void]$plan.AppendLine('# Generated: ' + (Get-Date -Format 'o'))
    [void]$plan.AppendLine('# Run as Administrator.')
    [void]$plan.AppendLine('if ((Read-Host "This reverts changes listed below. Type YES to continue") -ne "YES") { return }')
    [void]$plan.AppendLine('')

    if ($RegistryBackupPath -and (Test-Path $RegistryBackupPath)) {
        [void]$plan.AppendLine('## Registry')
        [void]$plan.AppendLine("# Backup: $RegistryBackupPath")
        [void]$plan.AppendLine("reg import `"$RegistryBackupPath`"")
        [void]$plan.AppendLine('')
    }
    foreach ($r in $Results.Values) {
        if ($r.Artifacts.ContainsKey('RollbackHint')) {
            [void]$plan.AppendLine("## $($r.Name)")
            [void]$plan.AppendLine($r.Artifacts['RollbackHint'])
            [void]$plan.AppendLine('')
        }
        if ($r.Artifacts.ContainsKey('ServiceStateSnapshot')) {
            [void]$plan.AppendLine("## $($r.Name) — restore service states")
            $snap = $r.Artifacts['ServiceStateSnapshot']
            $pairs = if ($snap -is [hashtable]) { $snap.GetEnumerator() }
            else { $snap.PSObject.Properties | ForEach-Object { [pscustomobject]@{ Key = $_.Name; Value = $_.Value } } }
            foreach ($kv in $pairs) {
                [void]$plan.AppendLine("# $($kv.Key) was $($kv.Value)")
            }
            [void]$plan.AppendLine('')
        }
    }
    $path = Join-Path $BackupRoot 'Rollback.ps1'
    $plan.ToString() | Out-File -FilePath $path -Encoding UTF8
    return $path
}
