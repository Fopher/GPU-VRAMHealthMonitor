# Config.Tests.ps1 - tests for config defaults, clamping, safety filters, and UTF-8 persistence.
# Pure ASCII.

Describe 'Config Defaults and Resolution' {
    It 'returns safe alert-only defaults with empty autoResetRules and quietApps' {
        $cfg = Get-GvhDefaultConfig
        Assert-Equal 0 $cfg.gpuIndex
        Assert-Equal 85 $cfg.warnUsedPercent
        Assert-Equal 92 $cfg.criticalUsedPercent
        Assert-Equal 1536 $cfg.minFreeMiBWarning
        Assert-False $cfg.alertsPaused
        Assert-Equal 0 (@($cfg.quietApps).Count)
        Assert-Equal 0 (@($cfg.autoResetRules).Count)
        Assert-True (@($cfg.protectedProcesses) -contains 'dwm')
        Assert-True (@($cfg.aiProcesses) -contains 'ollama_llama_server')
    }

    It 'merges partial config objects over defaults' {
        $partial = [PSCustomObject]@{
            warnUsedPercent = 80
            alertsPaused = $true
            quietApps = @('Cyberpunk2077.exe', 'eldenring')
        }
        $cfg = Resolve-GvhConfig $partial
        Assert-Equal 80 $cfg.warnUsedPercent
        Assert-Equal 92 $cfg.criticalUsedPercent
        Assert-True $cfg.alertsPaused
        Assert-Equal 2 (@($cfg.quietApps).Count)
        Assert-Equal 'cyberpunk2077' $cfg.quietApps[0]
        Assert-Equal 'eldenring' $cfg.quietApps[1]
    }

    It 'clamps out-of-range numeric values and keeps critical >= warn' {
        $bad = [PSCustomObject]@{
            gpuIndex = -3
            warnUsedPercent = 96
            criticalUsedPercent = 70
            minFreeMiBWarning = -50
            refreshIntervalSeconds = 0
            watchdogCooldownMinutes = 9999
        }
        $cfg = Resolve-GvhConfig $bad
        Assert-Equal 0 $cfg.gpuIndex
        Assert-Equal 96 $cfg.warnUsedPercent
        Assert-Equal 96 $cfg.criticalUsedPercent
        Assert-Equal 0 $cfg.minFreeMiBWarning
        Assert-Equal 1 $cfg.refreshIntervalSeconds
        Assert-Equal 1440 $cfg.watchdogCooldownMinutes
    }

    It 'filters out auto-reset rules targeting protected or AI processes or below 256 MiB' {
        $raw = [PSCustomObject]@{
            autoResetRules = @(
                [PSCustomObject]@{ processName = 'dwm.exe'; thresholdMiB = 4096 },
                [PSCustomObject]@{ processName = 'ollama_llama_server'; thresholdMiB = 4096 },
                [PSCustomObject]@{ processName = 'leakyhelper'; thresholdMiB = 100 },
                [PSCustomObject]@{ processName = 'LeakyHelper.exe'; thresholdMiB = 2048 },
                [PSCustomObject]@{ processName = 'leakyhelper'; thresholdMiB = 3072 }
            )
        }
        $cfg = Resolve-GvhConfig $raw
        Assert-Equal 1 (@($cfg.autoResetRules).Count)
        Assert-Equal 'leakyhelper' $cfg.autoResetRules[0].processName
        Assert-Equal 2048 $cfg.autoResetRules[0].thresholdMiB
    }

    It 'round-trips config to disk as UTF-8 without BOM' {
        $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-cfg-test-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null
        try {
            $cfgFile = Join-Path $tmpDir 'config.json'
            $orig = Get-GvhDefaultConfig
            $orig.warnUsedPercent = 82
            $orig.criticalUsedPercent = 94
            $orig.quietApps = @('gameA')
            [void](Save-GvhConfig -Config $orig -ConfigPath $cfgFile)

            $bytes = [System.IO.File]::ReadAllBytes($cfgFile)
            Assert-True ($bytes.Length -gt 10)
            $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
            Assert-False $hasBom 'Saved config.json must not have a UTF-8 BOM.'

            $loaded = Read-GvhConfig -ConfigPath $cfgFile
            Assert-Equal 82 $loaded.warnUsedPercent
            Assert-Equal 94 $loaded.criticalUsedPercent
            Assert-Equal 'gamea' $loaded.quietApps[0]
        } finally {
            Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'returns defaults cleanly when config file is missing or corrupt' {
        $missing = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-missing-' + [guid]::NewGuid().ToString('N') + '.json')
        $c1 = Read-GvhConfig -ConfigPath $missing
        Assert-Equal 85 $c1.warnUsedPercent

        $badFile = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-bad-' + [guid]::NewGuid().ToString('N') + '.json')
        try {
            [System.IO.File]::WriteAllText($badFile, '{ not valid json', (New-Object System.Text.UTF8Encoding($false)))
            $c2 = Read-GvhConfig -ConfigPath $badFile
            Assert-Equal 85 $c2.warnUsedPercent
        } finally {
            Remove-Item -LiteralPath $badFile -Force -ErrorAction SilentlyContinue
        }
    }
}
