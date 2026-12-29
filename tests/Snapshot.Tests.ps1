# Snapshot.Tests.ps1 - tests for NVIDIA CSV parsing, registry decoding, process classification, and anomalies.
# Pure ASCII.

Describe 'GPU Provider Parsing' {
    It 'parses a standard nvidia-smi CSV line with vitals' {
        $g = Parse-GvhNvidiaCsvLine '0, NVIDIA GeForce RTX 4080, 9420, 6956, 16376, 52, 84.3, 28'
        Assert-NotNull $g
        Assert-Equal 0 $g.Index
        Assert-Equal 'NVIDIA GeForce RTX 4080' $g.Name
        Assert-Equal 9420 $g.UsedMiB
        Assert-Equal 6956 $g.FreeMiB
        Assert-Equal 16376 $g.TotalMiB
        Assert-Equal 52 $g.TempC
        Assert-Equal 84 $g.PowerW
        Assert-Equal 28 $g.UtilPct
        Assert-Equal 'NVIDIA (nvidia-smi)' $g.Provider
    }

    It 'handles [N/A] and [Not Supported] fields cleanly' {
        $g = Parse-GvhNvidiaCsvLine '1, NVIDIA T400, 512, 3584, 4096, [N/A], [Not Supported], 5'
        Assert-NotNull $g
        Assert-Equal 1 $g.Index
        Assert-Null $g.TempC
        Assert-Null $g.PowerW
        Assert-Equal 5 $g.UtilPct
    }

    It 'returns null for malformed or zero-VRAM CSV lines' {
        Assert-Null (Parse-GvhNvidiaCsvLine '')
        Assert-Null (Parse-GvhNvidiaCsvLine '0, Bad, 100')
        Assert-Null (Parse-GvhNvidiaCsvLine '0, Bad, 0, 0, 0')
    }

    It 'decodes 64-bit registry memory values from byte arrays and integers' {
        $bytes8 = [System.BitConverter]::GetBytes([uint64]17171480576)
        Assert-Equal 17171480576 (Convert-GvhMemoryBytesValue $bytes8)

        $bytes4 = [System.BitConverter]::GetBytes([uint32]2147483648)
        Assert-Equal 2147483648 (Convert-GvhMemoryBytesValue $bytes4)

        Assert-Equal 8589934592 (Convert-GvhMemoryBytesValue ([int64]8589934592))
        Assert-Null (Convert-GvhMemoryBytesValue $null)
    }
}

Describe 'Process Classification and WDDM Anomaly Detection' {
    It 'classifies system, AI, normal app, and >card-size WDDM anomaly rows accurately' {
        $cfg = Get-GvhDefaultConfig
        $samples = @(
            [PSCustomObject]@{ InstanceName = 'pid_100_luid_0'; Path = '\\host\gpu process memory(pid_100_luid_0)\local usage'; CookedValue = 500MB },
            [PSCustomObject]@{ InstanceName = 'pid_100_luid_0'; Path = '\\host\gpu process memory(pid_100_luid_0)\dedicated usage'; CookedValue = 25000MB },
            [PSCustomObject]@{ InstanceName = 'pid_200_luid_0'; Path = '\\host\gpu process memory(pid_200_luid_0)\local usage'; CookedValue = 4096MB },
            [PSCustomObject]@{ InstanceName = 'pid_300_luid_0'; Path = '\\host\gpu process memory(pid_300_luid_0)\local usage'; CookedValue = 640MB },
            [PSCustomObject]@{ InstanceName = 'pid_400_luid_0'; Path = '\\host\gpu process memory(pid_400_luid_0)\local usage'; CookedValue = 10MB }
        )
        $procMap = @{
            100 = 'dwm'
            200 = 'ollama_llama_server'
            300 = 'chrome'
            400 = 'smallapp'
        }
        $res = Build-GvhProcessRows -CounterSamples $samples -ProcessMap $procMap -TotalMiB 16376 -Config $cfg -SelfPid 9999
        Assert-Equal 3 (@($res.Rows).Count)
        Assert-Equal 'dwm' $res.Rows[0].Name
        Assert-True $res.Rows[0].IsAnomaly
        Assert-True $res.Rows[0].Protected
        Assert-Equal 'ollama_llama_server' $res.Rows[1].Name
        Assert-True $res.Rows[1].IsAi
        Assert-True $res.Rows[1].Protected
        Assert-Equal 'chrome' $res.Rows[2].Name
        Assert-False $res.Rows[2].Protected
        Assert-False $res.Rows[2].IsAnomaly
    }

    It 'detects active quiet apps even when they are not top VRAM rows' {
        $cfg = Get-GvhDefaultConfig
        $cfg.quietApps = @('MyGame.exe')
        $procMap = @{
            100 = 'dwm'
            555 = 'MyGame'
        }
        $res = Build-GvhProcessRows -CounterSamples @() -ProcessMap $procMap -TotalMiB 8192 -Config $cfg -SelfPid 9999
        Assert-Equal 1 (@($res.ActiveQuietApps).Count)
        Assert-Equal 'mygame' $res.ActiveQuietApps[0]
    }

    It 'produces clean synthetic demo snapshot with zero errors' {
        $snap = Get-GvhDemoSnapshot -Config (Get-GvhDefaultConfig)
        Assert-Equal 'NVIDIA GeForce RTX 4080' $snap.GpuName
        Assert-Equal 'ok' $snap.AlertLevel
        Assert-True (@($snap.Processes).Count -ge 5)
        $report = Format-GvhTextReport -Snap $snap -Config (Get-GvhDefaultConfig)
        Assert-Contains $report 'GPU-VRAM Health Snapshot'
        Assert-Contains $report 'ollama_llama_server'
    }
}
