# Watchdog.Tests.ps1 - tests for threshold evaluation, quiet mode, pause, cooldown, and auto-reset guards.
# Pure ASCII.

Describe 'Health Evaluation Thresholds' {
    It 'returns ok when VRAM usage is below warning threshold and free VRAM is healthy' {
        $cfg = Get-GvhDefaultConfig
        $gpu = [PSCustomObject]@{ UsedMiB = 8000; FreeMiB = 8376; TotalMiB = 16376; Provider = 'NVIDIA (nvidia-smi)' }
        $ev = Evaluate-GvhHealth -GpuInfo $gpu -Processes @() -Config $cfg
        Assert-Equal 'ok' $ev.AlertLevel
        Assert-Equal '' $ev.AlertKey
        Assert-Equal 49 $ev.UsedPct
    }

    It 'returns warn at warnUsedPercent and error at criticalUsedPercent' {
        $cfg = Get-GvhDefaultConfig
        $proc = [PSCustomObject]@{ Pid = 10; Name = 'chrome'; LocalMB = 1200; Protected = $false; IsAi = $false; IsAnomaly = $false }
        $gpuWarn = [PSCustomObject]@{ UsedMiB = 14000; FreeMiB = 2376; TotalMiB = 16376; Provider = 'NVIDIA (nvidia-smi)' }
        $evWarn = Evaluate-GvhHealth -GpuInfo $gpuWarn -Processes @($proc) -Config $cfg
        Assert-Equal 'warn' $evWarn.AlertLevel
        Assert-Equal 'warn:chrome' $evWarn.AlertKey

        $gpuCrit = [PSCustomObject]@{ UsedMiB = 15200; FreeMiB = 1176; TotalMiB = 16376; Provider = 'NVIDIA (nvidia-smi)' }
        $evCrit = Evaluate-GvhHealth -GpuInfo $gpuCrit -Processes @($proc) -Config $cfg
        Assert-Equal 'error' $evCrit.AlertLevel
        Assert-Equal 'critical:chrome' $evCrit.AlertKey
    }

    It 'triggers warn when free VRAM drops below minFreeMiBWarning even below warn%' {
        $cfg = Get-GvhDefaultConfig
        $cfg.warnUsedPercent = 95
        $cfg.criticalUsedPercent = 98
        $cfg.minFreeMiBWarning = 1500
        $gpu = [PSCustomObject]@{ UsedMiB = 7000; FreeMiB = 1192; TotalMiB = 8192; Provider = 'Windows WDDM (Fallback)' }
        $ev = Evaluate-GvhHealth -GpuInfo $gpu -Processes @() -Config $cfg
        Assert-Equal 'warn' $ev.AlertLevel
        Assert-Contains $ev.AlertText 'minimum threshold'
    }

    It 'estimates used VRAM from process sum when fallback adapter counter is null' {
        $cfg = Get-GvhDefaultConfig
        $gpu = [PSCustomObject]@{ UsedMiB = $null; FreeMiB = $null; TotalMiB = 8192; Provider = 'Windows WDDM (Fallback)' }
        $ev = Evaluate-GvhHealth -GpuInfo $gpu -Processes @() -ProcessSumMiB 4096 -Config $cfg
        Assert-True $ev.UsedIsEstimated
        Assert-Equal 4096 $ev.UsedMiB
        Assert-Equal 4096 $ev.FreeMiB
        Assert-Equal 50 $ev.UsedPct
    }

    It 'suppresses alerts when alertsPaused is true or a quiet app is running' {
        $cfg = Get-GvhDefaultConfig
        $cfg.alertsPaused = $true
        $gpu = [PSCustomObject]@{ UsedMiB = 15900; FreeMiB = 476; TotalMiB = 16376; Provider = 'NVIDIA (nvidia-smi)' }
        $evPaused = Evaluate-GvhHealth -GpuInfo $gpu -Processes @() -Config $cfg
        Assert-Equal 'info' $evPaused.AlertLevel
        Assert-Equal '' $evPaused.AlertKey

        $cfg.alertsPaused = $false
        $evQuiet = Evaluate-GvhHealth -GpuInfo $gpu -Processes @() -ActiveQuietApps @('mygame') -Config $cfg
        Assert-Equal 'info' $evQuiet.AlertLevel
        Assert-Equal '' $evQuiet.AlertKey
        Assert-True $evQuiet.IsQuiet
    }
}

Describe 'Cooldown Gating and Optional Auto-Reset' {
    It 'gates repeat alerts by cooldown window while allowing new alert keys' {
        Assert-True (Test-GvhShouldSendAlert -AlertKey 'warn:chrome' -PrevAlertKey '' -PrevAlertEpoch 0 -NowEpoch 10000 -CooldownMinutes 30)
        Assert-False (Test-GvhShouldSendAlert -AlertKey 'warn:chrome' -PrevAlertKey 'warn:chrome' -PrevAlertEpoch 10000 -NowEpoch 10600 -CooldownMinutes 30)
        Assert-True (Test-GvhShouldSendAlert -AlertKey 'warn:chrome' -PrevAlertKey 'warn:chrome' -PrevAlertEpoch 10000 -NowEpoch 11800 -CooldownMinutes 30)
        Assert-True (Test-GvhShouldSendAlert -AlertKey 'critical:chrome' -PrevAlertKey 'warn:chrome' -PrevAlertEpoch 10000 -NowEpoch 10060 -CooldownMinutes 30)
        Assert-False (Test-GvhShouldSendAlert -AlertKey '' -PrevAlertKey '' -PrevAlertEpoch 0 -NowEpoch 10000 -CooldownMinutes 30)
    }

    It 'never emits auto-reset candidates by default or for protected/AI/anomaly rows' {
        $def = Get-GvhDefaultConfig
        $rows = @(
            [PSCustomObject]@{ Pid = 1; Name = 'dwm'; LocalMB = 5000; Protected = $true; IsAi = $false; IsAnomaly = $false },
            [PSCustomObject]@{ Pid = 2; Name = 'ollama_llama_server'; LocalMB = 9000; Protected = $true; IsAi = $true; IsAnomaly = $false },
            [PSCustomObject]@{ Pid = 3; Name = 'leakyhelper'; LocalMB = 25000; AnomalyMB = 25000; Protected = $false; IsAi = $false; IsAnomaly = $true },
            [PSCustomObject]@{ Pid = 4; Name = 'leakyhelper'; LocalMB = 4200; Protected = $false; IsAi = $false; IsAnomaly = $false }
        )
        $evDef = Evaluate-GvhHealth -GpuInfo ([PSCustomObject]@{ UsedMiB = 9000; FreeMiB = 7376; TotalMiB = 16376 }) -Processes $rows -Config $def
        Assert-Equal 0 (@($evDef.AutoResetCandidates).Count)

        $cfgRule = Get-GvhDefaultConfig
        $cfgRule.autoResetRules = @([PSCustomObject]@{ processName = 'leakyhelper'; thresholdMiB = 4096 })
        $evRule = Evaluate-GvhHealth -GpuInfo ([PSCustomObject]@{ UsedMiB = 9000; FreeMiB = 7376; TotalMiB = 16376 }) -Processes $rows -Config $cfgRule
        Assert-Equal 1 (@($evRule.AutoResetCandidates).Count)
        Assert-Equal 4 $evRule.AutoResetCandidates[0].Pid
    }
}
