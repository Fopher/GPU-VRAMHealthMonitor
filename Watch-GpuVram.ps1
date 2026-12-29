# Watch-GpuVram.ps1 - lightweight background VRAM health watchdog.
#
# Alert-only by default. Respects alertsPaused and quietApps in config.json.
# Optional autoResetRules start empty and never target protected or AI processes.
#
# Compatible with Windows PowerShell 5.1 and PowerShell 7+. Pure ASCII.

param(
    [string]$ConfigPath,
    [switch]$DryRun,
    [switch]$TestToast
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'src\Core.ps1')

$dataDir = Get-GvhDefaultDataDir
if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $cfgFile = Join-Path $dataDir 'config.json'
} else {
    $cfgFile = $ConfigPath
    $cfgParent = Split-Path -Parent $ConfigPath
    if (-not [string]::IsNullOrWhiteSpace($cfgParent)) {
        $dataDir = $cfgParent
    }
}
$logFile = Join-Path (Join-Path $dataDir 'logs') 'watchdog.log'
$stateFile = Join-Path $dataDir 'watchdog-state.json'
$cfg = Read-GvhConfig -ConfigPath $cfgFile

if ($TestToast) {
    $ok = Send-GvhToast -Title 'GPU VRAM Health Monitor Test' -Body 'Toast notifications are working.' -DryRun:$DryRun
    Write-Output ('TestToast sent: ' + $ok)
    exit 0
}

$nowEpoch = [int64][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
$nowStr = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
$state = Read-GvhWatchState -StateFile $stateFile
$snap = Get-GvhHealthSnapshot -Config $cfg -DataDir $dataDir

# Step 1: Optional opt-in auto-reset rules (empty by default; protected/AI/anomalies excluded).
$reaped = @()
if (-not $cfg.alertsPaused -and (-not $snap.IsQuiet) -and (@($snap.AutoResetCandidates).Count -gt 0)) {
    $blockedSet = @{}
    foreach ($p in @($cfg.protectedProcesses)) { $blockedSet[(Normalize-GvhProcessName $p)] = $true }
    foreach ($a in @($cfg.aiProcesses)) { $blockedSet[(Normalize-GvhProcessName $a)] = $true }

    foreach ($cand in @($snap.AutoResetCandidates)) {
        $normCand = Normalize-GvhProcessName $cand.Name
        if ($blockedSet.ContainsKey($normCand)) { continue }
        $live = Get-Process -Id $cand.Pid -ErrorAction SilentlyContinue
        if ($null -eq $live) { continue }
        if ((Normalize-GvhProcessName $live.ProcessName) -ne $normCand) { continue }
        $detail = ('{0} (PID {1}) reached {2:N0} MiB (rule {3} MiB)' -f $cand.Name, $cand.Pid, $cand.LocalMB, $cand.ThresholdMiB)
        if ($DryRun) {
            Write-GvhWatchLog -Message ('DRY-RUN would auto-reset ' + $detail) -LogFile $logFile -DryRun
            $reaped += $detail
        } else {
            try {
                Stop-Process -Id $cand.Pid -Force -ErrorAction Stop
                Write-GvhWatchLog -Message ('AUTO-RESET ' + $detail) -LogFile $logFile
                $reaped += $detail
            } catch {
                Write-GvhWatchLog -Message ('auto-reset failed for ' + $detail + ': ' + $_.Exception.Message) -LogFile $logFile
            }
        }
    }

    if ($reaped.Count -gt 0) {
        [void](Send-GvhToast -Title 'GPU VRAM Health: Auto-Reset' -Body ('Reset ' + ($reaped -join '; ') + '.') -DryRun:$DryRun)
        $state['last_reap_time'] = $nowStr
        $state['last_reap_detail'] = ($reaped -join '; ')
        if (-not $DryRun) {
            Start-Sleep -Seconds 2
            $snap = Get-GvhHealthSnapshot -Config $cfg -DataDir $dataDir
        }
    }
}

# Step 2: Alert evaluation (suppressed when paused or a configured quiet app is running).
$status = 'ok'
if ($cfg.alertsPaused) {
    $status = 'paused'
} elseif ($snap.IsQuiet) {
    $status = 'quiet'
} elseif ($snap.AlertLevel -eq 'error') {
    $status = 'critical'
} elseif ($snap.AlertLevel -eq 'warn' -and (-not [string]::IsNullOrEmpty($snap.AlertKey))) {
    $status = if ($snap.AlertKey.StartsWith('anomaly:')) { 'anomaly' } else { 'warn' }
} elseif ($snap.Provider -eq 'Unavailable') {
    $status = 'unavailable'
}

if ((-not $cfg.alertsPaused) -and (-not $snap.IsQuiet) -and (-not [string]::IsNullOrEmpty($snap.AlertKey))) {
    $prevKey = [string]$state['last_alert_key']
    $prevEpoch = [int64]$state['last_alert_epoch']
    if (Test-GvhShouldSendAlert -AlertKey $snap.AlertKey -PrevAlertKey $prevKey -PrevAlertEpoch $prevEpoch -NowEpoch $nowEpoch -CooldownMinutes $cfg.watchdogCooldownMinutes) {
        Write-GvhWatchLog -Message ('ALERT [' + $status + '] ' + $snap.AlertText) -LogFile $logFile -DryRun:$DryRun
        $title = if ($status -eq 'critical') { 'GPU VRAM Health: Critical' } else { 'GPU VRAM Health: Warning' }
        [void](Send-GvhToast -Title $title -Body $snap.AlertText -DryRun:$DryRun)
        $state['last_alert_epoch'] = $nowEpoch
        $state['last_alert_key'] = $snap.AlertKey
    } else {
        $elapsed = [math]::Round(($nowEpoch - $prevEpoch) / 60.0, 1)
        Write-GvhWatchLog -Message ('suppressed repeat alert (' + $elapsed + 'm < ' + $cfg.watchdogCooldownMinutes + 'm): ' + $snap.AlertKey) -LogFile $logFile -DryRun:$DryRun
    }
} elseif ($DryRun) {
    Write-GvhWatchLog -Message ('OK status=' + $status + ' provider=' + $snap.Provider + ' used=' + $snap.UsedMiB + '/' + $snap.TotalMiB + ' MiB free=' + $snap.FreeMiB + ' MiB') -LogFile $logFile -DryRun
}

if (-not $DryRun) {
    $state['last_check'] = $nowStr
    $state['last_used_mib'] = if ($null -ne $snap.UsedMiB) { [int]$snap.UsedMiB } else { 0 }
    $state['last_free_mib'] = if ($null -ne $snap.FreeMiB) { [int]$snap.FreeMiB } else { 0 }
    $state['last_total_mib'] = if ($null -ne $snap.TotalMiB) { [int]$snap.TotalMiB } else { 0 }
    $state['last_status'] = $status
    Save-GvhWatchState -State $state -StateFile $stateFile
}
exit 0
