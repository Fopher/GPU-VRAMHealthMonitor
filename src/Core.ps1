# Core.ps1 - pure data, config, GPU provider, anomaly detection, and alert helpers
# for GPU-VRAM Health Monitor.
#
# Compatible with Windows PowerShell 5.1 and PowerShell 7+. Pure ASCII.

$script:GvhUtf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:GvhDefaultTaskName = 'GpuVramHealthMonitor-Watchdog'

function Get-GvhDefaultDataDir {
    if ($env:LOCALAPPDATA) {
        return (Join-Path $env:LOCALAPPDATA 'GpuVramHealthMonitor')
    }
    if ($env:USERPROFILE) {
        return (Join-Path $env:USERPROFILE '.gpu-vram-health')
    }
    return (Join-Path ([System.IO.Path]::GetTempPath()) 'GpuVramHealthMonitor')
}

function Normalize-GvhProcessName {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return '' }
    $n = $Name.Trim().ToLowerInvariant()
    if ($n.EndsWith('.exe')) {
        $n = $n.Substring(0, $n.Length - 4)
    }
    return $n.Trim()
}

function ConvertTo-GvhStringList {
    param($InputValue)
    $out = New-Object System.Collections.Generic.List[string]
    $seen = @{}
    if ($null -eq $InputValue) {
        return ,$out.ToArray()
    }
    $items = @()
    if ($InputValue -is [string]) {
        $items = @($InputValue.Split(','))
    } else {
        $items = @($InputValue)
    }
    foreach ($it in $items) {
        $norm = Normalize-GvhProcessName ([string]$it)
        if ($norm.Length -gt 0 -and (-not $seen.ContainsKey($norm))) {
            $seen[$norm] = $true
            $out.Add($norm)
        }
    }
    return ,$out.ToArray()
}

function Get-GvhJsonProp {
    param($Obj, [string]$Name)
    if ($null -eq $Obj) { return $null }
    if ($Obj -is [System.Collections.IDictionary]) {
        if ($Obj.Contains($Name)) { return $Obj[$Name] }
        return $null
    }
    $prop = $Obj.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $null }
    return $prop.Value
}

function Get-GvhDefaultConfig {
    return [PSCustomObject]@{
        gpuIndex = 0
        warnUsedPercent = 85
        criticalUsedPercent = 92
        minFreeMiBWarning = 1536
        minProcessDisplayMiB = 50
        refreshIntervalSeconds = 3
        watchdogCooldownMinutes = 30
        alertsPaused = $false
        protectedProcesses = @(
            'dwm', 'csrss', 'wininit', 'winlogon', 'lsass', 'services', 'smss',
            'explorer', 'system', 'idle', 'svchost', 'audiodg', 'fontdrvhost',
            'sihost', 'taskhostw', 'ctfmon', 'runtimebroker'
        )
        aiProcesses = @(
            'ollama', 'ollama_llama_server', 'llama-server', 'lm studio',
            'koboldcpp', 'comfyui'
        )
        quietApps = @()
        autoResetRules = @()
    }
}

function Resolve-GvhConfig {
    param($RawConfig)
    $def = Get-GvhDefaultConfig
    $gpuIndex = $def.gpuIndex
    $warnPct = $def.warnUsedPercent
    $critPct = $def.criticalUsedPercent
    $minFree = $def.minFreeMiBWarning
    $minProc = $def.minProcessDisplayMiB
    $refreshSec = $def.refreshIntervalSeconds
    $cooldownMin = $def.watchdogCooldownMinutes
    $paused = $def.alertsPaused
    $protected = @($def.protectedProcesses)
    $ai = @($def.aiProcesses)
    $quiet = @($def.quietApps)
    $rulesRaw = @()

    if ($null -ne $RawConfig) {
        $v = Get-GvhJsonProp $RawConfig 'gpuIndex'
        if ($null -ne $v) { try { $gpuIndex = [int]$v } catch { } }

        $v = Get-GvhJsonProp $RawConfig 'warnUsedPercent'
        if ($null -ne $v) { try { $warnPct = [int]$v } catch { } }

        $v = Get-GvhJsonProp $RawConfig 'criticalUsedPercent'
        if ($null -ne $v) { try { $critPct = [int]$v } catch { } }

        $v = Get-GvhJsonProp $RawConfig 'minFreeMiBWarning'
        if ($null -ne $v) { try { $minFree = [int]$v } catch { } }

        $v = Get-GvhJsonProp $RawConfig 'minProcessDisplayMiB'
        if ($null -ne $v) { try { $minProc = [int]$v } catch { } }

        $v = Get-GvhJsonProp $RawConfig 'refreshIntervalSeconds'
        if ($null -ne $v) { try { $refreshSec = [int]$v } catch { } }

        $v = Get-GvhJsonProp $RawConfig 'watchdogCooldownMinutes'
        if ($null -ne $v) { try { $cooldownMin = [int]$v } catch { } }

        $v = Get-GvhJsonProp $RawConfig 'alertsPaused'
        if ($null -ne $v) { $paused = [bool]$v }

        $v = Get-GvhJsonProp $RawConfig 'protectedProcesses'
        if ($null -ne $v) { $protected = ConvertTo-GvhStringList $v }

        $v = Get-GvhJsonProp $RawConfig 'aiProcesses'
        if ($null -ne $v) { $ai = ConvertTo-GvhStringList $v }

        $v = Get-GvhJsonProp $RawConfig 'quietApps'
        if ($null -ne $v) { $quiet = ConvertTo-GvhStringList $v }

        $v = Get-GvhJsonProp $RawConfig 'autoResetRules'
        if ($null -ne $v) { $rulesRaw = @($v) }
    }

    if ($gpuIndex -lt 0) { $gpuIndex = 0 }
    if ($warnPct -lt 10) { $warnPct = 10 }
    if ($warnPct -gt 99) { $warnPct = 99 }
    if ($critPct -lt $warnPct) { $critPct = $warnPct }
    if ($critPct -gt 100) { $critPct = 100 }
    if ($minFree -lt 0) { $minFree = 0 }
    if ($minProc -lt 0) { $minProc = 0 }
    if ($refreshSec -lt 1) { $refreshSec = 1 }
    if ($refreshSec -gt 60) { $refreshSec = 60 }
    if ($cooldownMin -lt 1) { $cooldownMin = 1 }
    if ($cooldownMin -gt 1440) { $cooldownMin = 1440 }

    $blockedSet = @{}
    foreach ($p in $protected) { $blockedSet[$p] = $true }
    foreach ($a in $ai) { $blockedSet[$a] = $true }

    $cleanRules = New-Object System.Collections.Generic.List[object]
    $seenRule = @{}
    foreach ($r in $rulesRaw) {
        if ($null -eq $r) { continue }
        $rName = Normalize-GvhProcessName ([string](Get-GvhJsonProp $r 'processName'))
        $rThreshRaw = Get-GvhJsonProp $r 'thresholdMiB'
        if ([string]::IsNullOrEmpty($rName) -or $null -eq $rThreshRaw) { continue }
        if ($blockedSet.ContainsKey($rName)) { continue }
        $rThresh = 0
        try { $rThresh = [int]$rThreshRaw } catch { continue }
        if ($rThresh -lt 256) { continue }
        if ($seenRule.ContainsKey($rName)) { continue }
        $seenRule[$rName] = $true
        $cleanRules.Add([PSCustomObject]@{
            processName = $rName
            thresholdMiB = $rThresh
        })
    }

    return [PSCustomObject]@{
        gpuIndex = $gpuIndex
        warnUsedPercent = $warnPct
        criticalUsedPercent = $critPct
        minFreeMiBWarning = $minFree
        minProcessDisplayMiB = $minProc
        refreshIntervalSeconds = $refreshSec
        watchdogCooldownMinutes = $cooldownMin
        alertsPaused = $paused
        protectedProcesses = @($protected)
        aiProcesses = @($ai)
        quietApps = @($quiet)
        autoResetRules = @($cleanRules.ToArray())
    }
}

function Read-GvhConfig {
    param([string]$ConfigPath)
    if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
        $ConfigPath = Join-Path (Get-GvhDefaultDataDir) 'config.json'
    }
    if (-not (Test-Path -LiteralPath $ConfigPath)) {
        return (Resolve-GvhConfig $null)
    }
    try {
        $raw = [System.IO.File]::ReadAllText($ConfigPath, [System.Text.Encoding]::UTF8).TrimStart([char]0xFEFF)
        if ([string]::IsNullOrWhiteSpace($raw)) {
            return (Resolve-GvhConfig $null)
        }
        $parsed = $raw | ConvertFrom-Json
        return (Resolve-GvhConfig $parsed)
    } catch {
        return (Resolve-GvhConfig $null)
    }
}

function Save-GvhConfig {
    param(
        [Parameter(Mandatory = $true)]$Config,
        [Parameter(Mandatory = $true)][string]$ConfigPath
    )
    $resolved = Resolve-GvhConfig $Config
    $parent = Split-Path -Parent $ConfigPath
    if (-not [string]::IsNullOrWhiteSpace($parent) -and (-not (Test-Path -LiteralPath $parent))) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    $ordered = [ordered]@{
        gpuIndex = [int]$resolved.gpuIndex
        warnUsedPercent = [int]$resolved.warnUsedPercent
        criticalUsedPercent = [int]$resolved.criticalUsedPercent
        minFreeMiBWarning = [int]$resolved.minFreeMiBWarning
        minProcessDisplayMiB = [int]$resolved.minProcessDisplayMiB
        refreshIntervalSeconds = [int]$resolved.refreshIntervalSeconds
        watchdogCooldownMinutes = [int]$resolved.watchdogCooldownMinutes
        alertsPaused = [bool]$resolved.alertsPaused
        protectedProcesses = @($resolved.protectedProcesses)
        aiProcesses = @($resolved.aiProcesses)
        quietApps = @($resolved.quietApps)
        autoResetRules = @($resolved.autoResetRules | ForEach-Object {
            [ordered]@{
                processName = [string]$_.processName
                thresholdMiB = [int]$_.thresholdMiB
            }
        })
    }
    $json = $ordered | ConvertTo-Json -Depth 5
    $tmp = $ConfigPath + '.tmp'
    [System.IO.File]::WriteAllText($tmp, $json, $script:GvhUtf8NoBom)
    Move-Item -LiteralPath $tmp -Destination $ConfigPath -Force
    return $resolved
}

function Parse-GvhOptionalNumber {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $t = $Text.Trim()
    if ($t -match '^\[.*\]$' -or $t -eq 'N/A') { return $null }
    $d = 0.0
    if ([double]::TryParse($t, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$d)) {
        return $d
    }
    return $null
}

function Parse-GvhNvidiaCsvLine {
    param([string]$Line)
    if ([string]::IsNullOrWhiteSpace($Line)) { return $null }
    $parts = $Line.Split(',')
    if ($parts.Length -lt 5) { return $null }
    $idxVal = Parse-GvhOptionalNumber $parts[0]
    $name = $parts[1].Trim()
    $usedVal = Parse-GvhOptionalNumber $parts[2]
    $freeVal = Parse-GvhOptionalNumber $parts[3]
    $totalVal = Parse-GvhOptionalNumber $parts[4]
    if ($null -eq $totalVal -or $totalVal -le 0) { return $null }

    $tempVal = if ($parts.Length -ge 6) { Parse-GvhOptionalNumber $parts[5] } else { $null }
    $powerVal = if ($parts.Length -ge 7) { Parse-GvhOptionalNumber $parts[6] } else { $null }
    $utilVal = if ($parts.Length -ge 8) { Parse-GvhOptionalNumber $parts[7] } else { $null }

    return [PSCustomObject]@{
        Index = if ($null -ne $idxVal) { [int]$idxVal } else { 0 }
        Name = if ($name.Length -gt 0) { $name } else { 'NVIDIA GPU' }
        UsedMiB = if ($null -ne $usedVal) { [int][math]::Round($usedVal) } else { $null }
        FreeMiB = if ($null -ne $freeVal) { [int][math]::Round($freeVal) } else { $null }
        TotalMiB = [int][math]::Round($totalVal)
        TempC = if ($null -ne $tempVal) { [int][math]::Round($tempVal) } else { $null }
        PowerW = if ($null -ne $powerVal) { [int][math]::Round($powerVal) } else { $null }
        UtilPct = if ($null -ne $utilVal) { [int][math]::Round($utilVal) } else { $null }
        Provider = 'NVIDIA (nvidia-smi)'
    }
}

function Convert-GvhMemoryBytesValue {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [byte[]]) {
        if ($Value.Length -ge 8) {
            return [double][System.BitConverter]::ToUInt64($Value, 0)
        }
        if ($Value.Length -ge 4) {
            return [double][System.BitConverter]::ToUInt32($Value, 0)
        }
        return $null
    }
    try {
        $d = [double]$Value
        if ($d -gt 0) { return $d }
    } catch { }
    return $null
}

function Get-GvhNvidiaGpuInfo {
    param([int]$GpuIndex = 0)
    $nvCmd = Get-Command 'nvidia-smi' -ErrorAction SilentlyContinue
    if ($null -eq $nvCmd) { return $null }
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $nvOut = @(& $nvCmd.Source --query-gpu=index,name,memory.used,memory.free,memory.total,temperature.gpu,power.draw,utilization.gpu --format=csv,noheader,nounits 2>$null)
        $nvCode = $LASTEXITCODE
    } catch {
        return $null
    } finally {
        $ErrorActionPreference = $prevEap
    }
    if ($nvCode -ne 0 -or $nvOut.Count -eq 0) { return $null }

    $parsed = @()
    foreach ($line in $nvOut) {
        $item = Parse-GvhNvidiaCsvLine ([string]$line)
        if ($null -ne $item) { $parsed += $item }
    }
    if ($parsed.Count -eq 0) { return $null }

    foreach ($p in $parsed) {
        if ($p.Index -eq $GpuIndex) { return $p }
    }
    return $parsed[0]
}

function Get-GvhWindowsFallbackGpuInfo {
    param([int]$GpuIndex = 0)
    $skipPattern = 'Basic Display|Remote Display|Hyper-V|VMware|VirtualBox|Citrix|Parsec Virtual|Indirect Display'
    $adapters = @()

    try {
        $regPath = 'HKLM:\SYSTEM\ControlSet001\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}\0*'
        foreach ($key in @(Get-ItemProperty -Path $regPath -ErrorAction SilentlyContinue)) {
            $desc = Get-GvhJsonProp $key 'DriverDesc'
            if ([string]::IsNullOrWhiteSpace([string]$desc)) { continue }
            $descStr = ([string]$desc).Trim()
            if ($descStr -match $skipPattern) { continue }
            $bytes = Convert-GvhMemoryBytesValue (Get-GvhJsonProp $key 'HardwareInformation.qwMemorySize')
            if ($null -eq $bytes) {
                $bytes = Convert-GvhMemoryBytesValue (Get-GvhJsonProp $key 'HardwareInformation.MemorySize')
            }
            if ($null -ne $bytes -and $bytes -gt 0) {
                $adapters += [PSCustomObject]@{
                    Name = $descStr
                    TotalMiB = [int][math]::Round($bytes / 1MB)
                }
            }
        }
    } catch { }

    if ($adapters.Count -eq 0) {
        try {
            $cims = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue)
            foreach ($c in $cims) {
                $cname = [string](Get-GvhJsonProp $c 'Name')
                if ([string]::IsNullOrWhiteSpace($cname)) { continue }
                if ($cname -match $skipPattern) { continue }
                $bytes = Convert-GvhMemoryBytesValue (Get-GvhJsonProp $c 'AdapterRAM')
                $tot = if ($null -ne $bytes -and $bytes -gt 0) { [int][math]::Round($bytes / 1MB) } else { $null }
                $adapters += [PSCustomObject]@{
                    Name = $cname.Trim()
                    TotalMiB = $tot
                }
            }
        } catch { }
    }

    if ($adapters.Count -eq 0) { return $null }
    $pickIdx = if ($GpuIndex -ge 0 -and $GpuIndex -lt $adapters.Count) { $GpuIndex } else { 0 }
    $chosen = $adapters[$pickIdx]

    $usedMiB = $null
    try {
        $ac = Get-Counter '\GPU Adapter Memory(*)\Dedicated Usage' -ErrorAction SilentlyContinue
        if ($null -ne $ac) {
            $maxBytes = 0.0
            foreach ($s in @($ac.CounterSamples)) {
                $v = [double]$s.CookedValue
                if ($v -gt $maxBytes) { $maxBytes = $v }
            }
            if ($maxBytes -gt 0) {
                $usedMiB = [int][math]::Round($maxBytes / 1MB)
            }
        }
    } catch { }

    $utilPct = $null
    try {
        $ec = Get-Counter '\GPU Engine(*)\Utilization Percentage' -ErrorAction SilentlyContinue
        if ($null -ne $ec) {
            $sum3d = 0.0
            $found3d = $false
            foreach ($s in @($ec.CounterSamples)) {
                if ($s.InstanceName -match 'engtype_3D') {
                    $sum3d += [double]$s.CookedValue
                    $found3d = $true
                }
            }
            if ($found3d) {
                $utilPct = [int][math]::Min(100, [math]::Max(0, [math]::Round($sum3d)))
            }
        }
    } catch { }

    $freeMiB = if ($null -ne $chosen.TotalMiB -and $null -ne $usedMiB) {
        [int][math]::Max(0, $chosen.TotalMiB - $usedMiB)
    } else {
        $null
    }

    return [PSCustomObject]@{
        Index = $pickIdx
        Name = $chosen.Name
        UsedMiB = $usedMiB
        FreeMiB = $freeMiB
        TotalMiB = $chosen.TotalMiB
        TempC = $null
        PowerW = $null
        UtilPct = $utilPct
        Provider = 'Windows WDDM (Fallback)'
    }
}

function Build-GvhProcessRows {
    param(
        $CounterSamples,
        [hashtable]$ProcessMap,
        $TotalMiB,
        $Config,
        [int]$SelfPid = $PID
    )
    $protSet = @{}
    foreach ($p in @($Config.protectedProcesses)) { $protSet[(Normalize-GvhProcessName $p)] = $true }
    $aiSet = @{}
    foreach ($a in @($Config.aiProcesses)) { $aiSet[(Normalize-GvhProcessName $a)] = $true }
    $quietSet = @{}
    foreach ($q in @($Config.quietApps)) { $quietSet[(Normalize-GvhProcessName $q)] = $true }

    $anomalyThreshold = if ($null -ne $TotalMiB -and $TotalMiB -gt 0) {
        [double]$TotalMiB + 4096.0
    } else {
        32768.0
    }

    $localByPid = @{}
    $dedByPid = @{}
    foreach ($s in @($CounterSamples)) {
        if ($null -eq $s) { continue }
        $inst = [string](Get-GvhJsonProp $s 'InstanceName')
        $path = [string](Get-GvhJsonProp $s 'Path')
        $val = [double](Get-GvhJsonProp $s 'CookedValue')
        if ($inst -match 'pid_(\d+)') {
            $procId = [int]$Matches[1]
            if ($path -like '*\local usage') {
                if (-not $localByPid.ContainsKey($procId)) { $localByPid[$procId] = 0.0 }
                $localByPid[$procId] += $val
            } elseif ($path -like '*\dedicated usage') {
                if (-not $dedByPid.ContainsKey($procId)) { $dedByPid[$procId] = 0.0 }
                $dedByPid[$procId] += $val
            }
        }
    }

    $allPids = @{}
    foreach ($k in $localByPid.Keys) { $allPids[$k] = $true }
    foreach ($k in $dedByPid.Keys) { $allPids[$k] = $true }
    $hasLocal = ($localByPid.Count -gt 0)

    $rows = @()
    $processSumMiB = 0.0
    $minDisplay = [double]$Config.minProcessDisplayMiB

    foreach ($k in $allPids.Keys) {
        $procId = [int]$k
        $dedBytes = if ($dedByPid.ContainsKey($procId)) { [double]$dedByPid[$procId] } else { 0.0 }
        $localBytes = if ($hasLocal) {
            if ($localByPid.ContainsKey($procId)) { [double]$localByPid[$procId] } else { 0.0 }
        } else {
            $dedBytes
        }
        $localMb = [math]::Round($localBytes / 1MB, 1)
        $dedMb = [math]::Round($dedBytes / 1MB, 1)
        $pname = if ($null -ne $ProcessMap -and $ProcessMap.ContainsKey($procId)) {
            [string]$ProcessMap[$procId]
        } else {
            'unknown'
        }
        $norm = Normalize-GvhProcessName $pname
        $isAi = $aiSet.ContainsKey($norm)
        $isSysProt = $protSet.ContainsKey($norm) -or ($procId -eq $SelfPid)
        $isAnomaly = (-not $isAi) -and (($localMb -gt $anomalyThreshold) -or ($dedMb -gt $anomalyThreshold))
        $anomalyMb = [math]::Max($localMb, $dedMb)

        if ((-not $isAnomaly) -and ($localMb -ge 5.0)) {
            $processSumMiB += $localMb
        }

        if ($localMb -ge $minDisplay -or $isAnomaly -or ($isAi -and $localMb -ge 1.0)) {
            $statusTag = if ($isAnomaly) {
                'Counter anomaly (unverified)'
            } elseif ($isAi) {
                'AI / Protected app'
            } elseif ($isSysProt) {
                'System (protected)'
            } else {
                'App (safe to end)'
            }
            $rows += [PSCustomObject]@{
                Pid = $procId
                Name = $pname
                NormalizedName = $norm
                LocalMB = $localMb
                DedicatedMB = $dedMb
                AnomalyMB = $anomalyMb
                Status = $statusTag
                Protected = ($isSysProt -or $isAi)
                IsAi = $isAi
                IsAnomaly = $isAnomaly
            }
        }
    }

    $sortedRows = @($rows | Sort-Object -Property @{Expression = { $_.IsAnomaly }; Descending = $true}, @{Expression = { $_.LocalMB }; Descending = $true})

    $activeQuiet = @()
    $seenQuiet = @{}
    if ($quietSet.Count -gt 0 -and $null -ne $ProcessMap) {
        foreach ($pn in $ProcessMap.Values) {
            $nq = Normalize-GvhProcessName ([string]$pn)
            if ($quietSet.ContainsKey($nq) -and (-not $seenQuiet.ContainsKey($nq))) {
                $seenQuiet[$nq] = $true
                $activeQuiet += $nq
            }
        }
    }

    return [PSCustomObject]@{
        Rows = $sortedRows
        ProcessSumMiB = [math]::Round($processSumMiB, 0)
        ActiveQuietApps = @($activeQuiet | Sort-Object)
    }
}

function Get-GvhLiveProcessRows {
    param(
        $TotalMiB,
        $Config
    )
    $samples = @()
    try {
        $ctr = Get-Counter @('\GPU Process Memory(*)\Local Usage', '\GPU Process Memory(*)\Dedicated Usage') -ErrorAction SilentlyContinue
        if ($null -ne $ctr) {
            $samples = @($ctr.CounterSamples)
        }
    } catch { }

    $procMap = @{}
    try {
        foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) {
            $procMap[[int]$p.Id] = [string]$p.ProcessName
        }
    } catch { }

    return (Build-GvhProcessRows -CounterSamples $samples -ProcessMap $procMap -TotalMiB $TotalMiB -Config $Config -SelfPid $PID)
}

function Evaluate-GvhHealth {
    param(
        $GpuInfo,
        $Processes,
        [double]$ProcessSumMiB = 0.0,
        [string[]]$ActiveQuietApps = @(),
        $Config
    )
    $usedMiB = $null
    $freeMiB = $null
    $totalMiB = $null
    $usedIsEstimated = $false

    if ($null -ne $GpuInfo) {
        $usedMiB = $GpuInfo.UsedMiB
        $freeMiB = $GpuInfo.FreeMiB
        $totalMiB = $GpuInfo.TotalMiB
    }

    if ($null -eq $usedMiB -and $ProcessSumMiB -gt 0) {
        $usedMiB = [int][math]::Round($ProcessSumMiB)
        $usedIsEstimated = $true
        if ($null -ne $totalMiB -and $totalMiB -gt 0) {
            $freeMiB = [int][math]::Max(0, $totalMiB - $usedMiB)
        }
    }

    $usedPct = if ($null -ne $totalMiB -and $totalMiB -gt 0 -and $null -ne $usedMiB) {
        [int][math]::Min(100, [math]::Max(0, [math]::Round(($usedMiB / [double]$totalMiB) * 100)))
    } else {
        $null
    }

    $procList = @($Processes)
    $anomalies = @($procList | Where-Object { $_.IsAnomaly })
    $isQuiet = (@($ActiveQuietApps).Count -gt 0)
    $isPaused = [bool]$Config.alertsPaused

    $autoResetCandidates = @()
    $rules = @($Config.autoResetRules)
    if ($rules.Count -gt 0) {
        $ruleMap = @{}
        foreach ($r in $rules) {
            $rn = Normalize-GvhProcessName ([string]$r.processName)
            if ($rn.Length -gt 0) { $ruleMap[$rn] = [int]$r.thresholdMiB }
        }
        foreach ($row in $procList) {
            if ($row.Protected -or $row.IsAi -or $row.IsAnomaly) { continue }
            $rn = Normalize-GvhProcessName ([string]$row.Name)
            if ($ruleMap.ContainsKey($rn) -and $row.LocalMB -ge $ruleMap[$rn]) {
                $autoResetCandidates += [PSCustomObject]@{
                    Pid = $row.Pid
                    Name = $row.Name
                    LocalMB = $row.LocalMB
                    ThresholdMiB = $ruleMap[$rn]
                }
            }
        }
    }

    $alertLevel = 'ok'
    $alertKey = ''
    $alertText = 'Healthy: VRAM usage is within configured limits.'

    if ($null -eq $GpuInfo) {
        $alertLevel = 'warn'
        $alertKey = ''
        $alertText = 'Unable to query GPU metrics via nvidia-smi or Windows display counters.'
    } elseif ($anomalies.Count -gt 0) {
        $topA = $anomalies[0]
        $alertLevel = 'warn'
        $alertKey = 'anomaly:' + (Normalize-GvhProcessName $topA.Name)
        $cardText = if ($null -ne $totalMiB) { ('the {0} MiB card' -f $totalMiB) } else { 'the physical card' }
        $physText = if ($null -ne $usedMiB -and $null -ne $totalMiB -and $null -ne $freeMiB) {
            ('Physical: {0}/{1} MiB used, {2} MiB free. ' -f $usedMiB, $totalMiB, $freeMiB)
        } else {
            ''
        }
        $aMb = Get-GvhJsonProp $topA 'AnomalyMB'
        if ($null -eq $aMb) { $aMb = $topA.LocalMB }
        $alertText = ('COUNTER ANOMALY: {0} (PID {1}) reports {2:N0} MB WDDM VRAM, above {3}. {4}Trust the VRAM bar above.' -f $topA.Name, $topA.Pid, $aMb, $cardText, $physText)
    } elseif ($isPaused) {
        $alertLevel = 'info'
        $alertKey = ''
        $alertText = 'Watchdog alerts are paused. Monitoring remains live in this window.'
    } elseif ($isQuiet) {
        $alertLevel = 'info'
        $alertKey = ''
        $alertText = ('Quiet mode active ({0} running); background VRAM alerts are suppressed.' -f (@($ActiveQuietApps) -join ', '))
    } else {
        $topNonProt = @($procList | Where-Object { (-not $_.Protected) -and (-not $_.IsAnomaly) } | Select-Object -First 1)
        $topName = if ($topNonProt.Count -gt 0) { $topNonProt[0].Name } else { 'gpu' }
        $hitCritPct = ($null -ne $usedPct -and $usedPct -ge $Config.criticalUsedPercent)
        $hitWarnPct = ($null -ne $usedPct -and $usedPct -ge $Config.warnUsedPercent)
        $hitMinFree = ($null -ne $freeMiB -and $Config.minFreeMiBWarning -gt 0 -and $freeMiB -lt $Config.minFreeMiBWarning)

        if ($hitCritPct) {
            $alertLevel = 'error'
            $alertKey = 'critical:' + (Normalize-GvhProcessName $topName)
            $alertText = ('CRITICAL: VRAM usage is at {0}% ({1:N0} MiB free, threshold {2}%). Consider closing {3} or reducing GPU load.' -f $usedPct, $freeMiB, $Config.criticalUsedPercent, $topName)
        } elseif ($hitWarnPct -or $hitMinFree) {
            $alertLevel = 'warn'
            $alertKey = 'warn:' + (Normalize-GvhProcessName $topName)
            if ($hitWarnPct) {
                $alertText = ('WARNING: VRAM usage is at {0}% ({1:N0} MiB free, warning threshold {2}%). Top app: {3}.' -f $usedPct, $freeMiB, $Config.warnUsedPercent, $topName)
            } else {
                $alertText = ('WARNING: Only {0:N0} MiB VRAM free (minimum threshold {1:N0} MiB). Top app: {2}.' -f $freeMiB, $Config.minFreeMiBWarning, $topName)
            }
        }
    }

    return [PSCustomObject]@{
        UsedMiB = $usedMiB
        FreeMiB = $freeMiB
        TotalMiB = $totalMiB
        UsedPct = $usedPct
        UsedIsEstimated = $usedIsEstimated
        AlertLevel = $alertLevel
        AlertKey = $alertKey
        AlertText = $alertText
        IsQuiet = $isQuiet
        ActiveQuietApps = @($ActiveQuietApps)
        AutoResetCandidates = @($autoResetCandidates)
    }
}

function Get-GvhDemoSnapshot {
    param($Config)
    if ($null -eq $Config) { $Config = Get-GvhDefaultConfig }
    $gpu = [PSCustomObject]@{
        Index = 0
        Name = 'NVIDIA GeForce RTX 4080'
        UsedMiB = 9420
        FreeMiB = 6956
        TotalMiB = 16376
        TempC = 52
        PowerW = 84
        UtilPct = 28
        Provider = 'NVIDIA (nvidia-smi)'
    }
    $rows = @(
        [PSCustomObject]@{ Pid = 4120; Name = 'ollama_llama_server'; NormalizedName = 'ollama_llama_server'; LocalMB = 6480.0; DedicatedMB = 6480.0; AnomalyMB = 6480.0; Status = 'AI / Protected app'; Protected = $true; IsAi = $true; IsAnomaly = $false }
        [PSCustomObject]@{ Pid = 8244; Name = 'chrome'; NormalizedName = 'chrome'; LocalMB = 980.5; DedicatedMB = 980.5; AnomalyMB = 980.5; Status = 'App (safe to end)'; Protected = $false; IsAi = $false; IsAnomaly = $false }
        [PSCustomObject]@{ Pid = 5912; Name = 'obs64'; NormalizedName = 'obs64'; LocalMB = 612.3; DedicatedMB = 612.3; AnomalyMB = 612.3; Status = 'App (safe to end)'; Protected = $false; IsAi = $false; IsAnomaly = $false }
        [PSCustomObject]@{ Pid = 1320; Name = 'dwm'; NormalizedName = 'dwm'; LocalMB = 418.2; DedicatedMB = 418.2; AnomalyMB = 418.2; Status = 'System (protected)'; Protected = $true; IsAi = $false; IsAnomaly = $false }
        [PSCustomObject]@{ Pid = 7088; Name = 'Discord'; NormalizedName = 'discord'; LocalMB = 244.0; DedicatedMB = 244.0; AnomalyMB = 244.0; Status = 'App (safe to end)'; Protected = $false; IsAi = $false; IsAnomaly = $false }
        [PSCustomObject]@{ Pid = 3304; Name = 'explorer'; NormalizedName = 'explorer'; LocalMB = 136.4; DedicatedMB = 136.4; AnomalyMB = 136.4; Status = 'System (protected)'; Protected = $true; IsAi = $false; IsAnomaly = $false }
    )
    $eval = Evaluate-GvhHealth -GpuInfo $gpu -Processes $rows -ProcessSumMiB 8871 -ActiveQuietApps @() -Config $Config
    $watch = [PSCustomObject]@{
        Installed = $true
        TaskState = 'Ready'
        LastCheck = '2026-12-28 16:00:00'
        LastStatus = 'ok'
        LastReap = 'none'
    }
    return [PSCustomObject]@{
        Timestamp = '2026-12-28 16:01:12'
        GpuName = $gpu.Name
        Provider = $gpu.Provider
        UsedMiB = $eval.UsedMiB
        FreeMiB = $eval.FreeMiB
        TotalMiB = $eval.TotalMiB
        UsedPct = $eval.UsedPct
        UsedIsEstimated = $eval.UsedIsEstimated
        TempC = $gpu.TempC
        PowerW = $gpu.PowerW
        UtilPct = $gpu.UtilPct
        AlertLevel = $eval.AlertLevel
        AlertKey = $eval.AlertKey
        AlertText = $eval.AlertText
        IsQuiet = $eval.IsQuiet
        ActiveQuietApps = $eval.ActiveQuietApps
        AutoResetCandidates = $eval.AutoResetCandidates
        Processes = $rows
        Watchdog = $watch
    }
}

function Read-GvhWatchState {
    param([string]$StateFile)
    $defaults = @{
        last_check = ''
        last_alert_epoch = [int64]0
        last_alert_key = ''
        last_reap_time = ''
        last_reap_detail = ''
        last_used_mib = 0
        last_free_mib = 0
        last_total_mib = 0
        last_status = 'unknown'
    }
    if ([string]::IsNullOrWhiteSpace($StateFile) -or (-not (Test-Path -LiteralPath $StateFile))) {
        return $defaults
    }
    try {
        $raw = [System.IO.File]::ReadAllText($StateFile, [System.Text.Encoding]::UTF8).TrimStart([char]0xFEFF)
        $obj = $raw | ConvertFrom-Json
        foreach ($p in $obj.PSObject.Properties) {
            $defaults[$p.Name] = $p.Value
        }
    } catch { }
    return $defaults
}

function Save-GvhWatchState {
    param(
        [hashtable]$State,
        [string]$StateFile
    )
    if ([string]::IsNullOrWhiteSpace($StateFile)) { return }
    try {
        $parent = Split-Path -Parent $StateFile
        if (-not [string]::IsNullOrWhiteSpace($parent) -and (-not (Test-Path -LiteralPath $parent))) {
            New-Item -ItemType Directory -Force -Path $parent | Out-Null
        }
        $json = $State | ConvertTo-Json -Depth 4
        $tmp = $StateFile + '.tmp'
        [System.IO.File]::WriteAllText($tmp, $json, $script:GvhUtf8NoBom)
        Move-Item -LiteralPath $tmp -Destination $StateFile -Force
    } catch { }
}

function Get-GvhWatchdogSummary {
    param(
        [string]$DataDir = (Get-GvhDefaultDataDir),
        [string]$TaskName = $script:GvhDefaultTaskName
    )
    $installed = $false
    $taskState = 'Not installed'
    try {
        $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        if ($null -ne $t) {
            $installed = $true
            $taskState = [string]$t.State
        }
    } catch { }

    $stateFile = Join-Path $DataDir 'watchdog-state.json'
    $lastCheck = 'never'
    $lastStatus = 'n/a'
    $lastReap = 'none'
    if (Test-Path -LiteralPath $stateFile) {
        $st = Read-GvhWatchState -StateFile $stateFile
        if ($st['last_check']) { $lastCheck = [string]$st['last_check'] }
        if ($st['last_status']) { $lastStatus = [string]$st['last_status'] }
        if ($st['last_reap_time']) { $lastReap = [string]$st['last_reap_time'] }
    }
    return [PSCustomObject]@{
        Installed = $installed
        TaskState = $taskState
        LastCheck = $lastCheck
        LastStatus = $lastStatus
        LastReap = $lastReap
    }
}

function Get-GvhHealthSnapshot {
    param(
        $Config,
        [string]$DataDir = (Get-GvhDefaultDataDir),
        [switch]$DemoMode
    )
    if ($null -eq $Config) { $Config = Get-GvhDefaultConfig }
    if ($DemoMode) { return (Get-GvhDemoSnapshot -Config $Config) }

    $gpu = Get-GvhNvidiaGpuInfo -GpuIndex $Config.gpuIndex
    if ($null -eq $gpu) {
        $gpu = Get-GvhWindowsFallbackGpuInfo -GpuIndex $Config.gpuIndex
    }
    $totForRows = if ($null -ne $gpu) { $gpu.TotalMiB } else { $null }
    $procInfo = Get-GvhLiveProcessRows -TotalMiB $totForRows -Config $Config
    $eval = Evaluate-GvhHealth `
        -GpuInfo $gpu `
        -Processes $procInfo.Rows `
        -ProcessSumMiB $procInfo.ProcessSumMiB `
        -ActiveQuietApps $procInfo.ActiveQuietApps `
        -Config $Config
    $watch = Get-GvhWatchdogSummary -DataDir $DataDir

    return [PSCustomObject]@{
        Timestamp = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
        GpuName = if ($null -ne $gpu) { $gpu.Name } else { 'Unknown GPU' }
        Provider = if ($null -ne $gpu) { $gpu.Provider } else { 'Unavailable' }
        UsedMiB = $eval.UsedMiB
        FreeMiB = $eval.FreeMiB
        TotalMiB = $eval.TotalMiB
        UsedPct = $eval.UsedPct
        UsedIsEstimated = $eval.UsedIsEstimated
        TempC = if ($null -ne $gpu) { $gpu.TempC } else { $null }
        PowerW = if ($null -ne $gpu) { $gpu.PowerW } else { $null }
        UtilPct = if ($null -ne $gpu) { $gpu.UtilPct } else { $null }
        AlertLevel = $eval.AlertLevel
        AlertKey = $eval.AlertKey
        AlertText = $eval.AlertText
        IsQuiet = $eval.IsQuiet
        ActiveQuietApps = $eval.ActiveQuietApps
        AutoResetCandidates = $eval.AutoResetCandidates
        Processes = $procInfo.Rows
        Watchdog = $watch
    }
}

function Format-GvhTextReport {
    param(
        [Parameter(Mandatory = $true)]$Snap,
        $Config = $null
    )
    $lines = @()
    $lines += ('GPU-VRAM Health Snapshot (' + $Snap.Timestamp + ')')
    $vitals = @()
    if ($null -ne $Snap.TempC) { $vitals += ('Temp ' + $Snap.TempC + 'C') }
    if ($null -ne $Snap.PowerW) { $vitals += ('Power ' + $Snap.PowerW + 'W') }
    if ($null -ne $Snap.UtilPct) { $vitals += ('Util ' + $Snap.UtilPct + '%') }
    $vitalText = if ($vitals.Count -gt 0) { ' | ' + ($vitals -join ' | ') } else { '' }
    $estTag = if ($Snap.UsedIsEstimated) { ' (est.)' } else { '' }
    $usedText = if ($null -ne $Snap.UsedMiB -and $null -ne $Snap.TotalMiB) {
        ('{0}/{1} MiB used{2} ({3} MiB free, {4}%)' -f $Snap.UsedMiB, $Snap.TotalMiB, $estTag, $Snap.FreeMiB, $Snap.UsedPct)
    } else {
        'unavailable'
    }
    $lines += ('GPU: {0} [{1}] | {2}{3}' -f $Snap.GpuName, $Snap.Provider, $usedText, $vitalText)
    if ($null -ne $Config) {
        $lines += ('Thresholds: Warn={0}% Critical={1}% MinFree={2} MiB | AlertsPaused={3}' -f $Config.warnUsedPercent, $Config.criticalUsedPercent, $Config.minFreeMiBWarning, $Config.alertsPaused)
    }
    $lines += ('Watchdog: task={0} last_check={1} status={2} last_reap={3}' -f $Snap.Watchdog.TaskState, $Snap.Watchdog.LastCheck, $Snap.Watchdog.LastStatus, $Snap.Watchdog.LastReap)
    $lines += ('Alert [{0}]: {1}' -f $Snap.AlertLevel, $Snap.AlertText)
    $procs = @($Snap.Processes)
    $lines += ('Top GPU Processes: ' + $procs.Count)
    foreach ($r in ($procs | Select-Object -First 10)) {
        $extra = if ($r.IsAnomaly) { (' WddmDedicatedMB=' + $r.DedicatedMB) } else { '' }
        $lines += ('  PID={0} Name={1} ResidentMB={2}{3} Status={4}' -f $r.Pid, $r.Name, $r.LocalMB, $extra, $r.Status)
    }
    return ($lines -join "`r`n")
}

function Write-GvhWatchLog {
    param(
        [string]$Message,
        [string]$LogFile,
        [switch]$DryRun
    )
    $line = ('{0} [watchdog] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message)
    if ($DryRun) {
        Write-Output $line
        return
    }
    if ([string]::IsNullOrWhiteSpace($LogFile)) { return }
    try {
        $dir = Split-Path -Parent $LogFile
        if (-not [string]::IsNullOrWhiteSpace($dir) -and (-not (Test-Path -LiteralPath $dir))) {
            New-Item -ItemType Directory -Force -Path $dir | Out-Null
        }
        if ((Test-Path -LiteralPath $LogFile) -and ((Get-Item -LiteralPath $LogFile).Length -gt 524288)) {
            $prevLog = $LogFile + '.1'
            Move-Item -LiteralPath $LogFile -Destination $prevLog -Force -ErrorAction SilentlyContinue
        }
        $fs = New-Object System.IO.FileStream($LogFile, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
        try {
            $sw = New-Object System.IO.StreamWriter($fs, $script:GvhUtf8NoBom)
            $sw.AutoFlush = $true
            $sw.WriteLine($line)
            $sw.Flush()
        } finally {
            $fs.Dispose()
        }
    } catch { }
}

function Test-GvhShouldSendAlert {
    param(
        [string]$AlertKey,
        [string]$PrevAlertKey,
        [int64]$PrevAlertEpoch,
        [int64]$NowEpoch,
        [int]$CooldownMinutes = 30
    )
    if ([string]::IsNullOrWhiteSpace($AlertKey)) { return $false }
    if ($AlertKey -ne $PrevAlertKey) { return $true }
    $elapsedMin = ($NowEpoch - $PrevAlertEpoch) / 60.0
    return ($elapsedMin -ge $CooldownMinutes)
}

function Send-GvhToast {
    param(
        [string]$Title,
        [string]$Body,
        [switch]$DryRun
    )
    if ($DryRun) {
        Write-Output ('[DRY-RUN TOAST] ' + $Title + ' | ' + $Body)
        return $true
    }
    try {
        [void][Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        [void][Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]
        $escTitle = [System.Security.SecurityElement]::Escape($Title)
        $escBody = [System.Security.SecurityElement]::Escape($Body)
        $xmlText = '<toast><visual><binding template="ToastGeneric"><text>' + $escTitle + '</text><text>' + $escBody + '</text></binding></visual></toast>'
        $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
        $xml.LoadXml($xmlText)
        $toast = New-Object Windows.UI.Notifications.ToastNotification $xml
        $appId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId).Show($toast)
        return $true
    } catch {
        return $false
    }
}
