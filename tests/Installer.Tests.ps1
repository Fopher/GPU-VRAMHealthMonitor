# Installer.Tests.ps1 - unit tests for the GUI-free installer helpers in InstallerCore.ps1.
# Covers path helpers, preflight, install-target validation, payload allowlist, install
# manifest round-trip and trust, settings baseline/dirty/validation, ISO duration parsing,
# shortcut generation, watchdog task component settings, failure injection, and the
# rollback journal. Pure ASCII; no WinForms; no real scheduled-task registration except a
# throwaway that is always cleaned up.

. (Join-Path $PSScriptRoot '..\installer\InstallerCore.ps1')

function New-GvhFakeSourceRoot {
    # Builds a throwaway source tree that mirrors the repo runtime layout, including
    # files under tests\ and tools\ that must never be scanned as runtime roots.
    $root = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-fake-src-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $root | Out-Null
    foreach ($sub in @('src', 'installer', 'tests', 'tools')) {
        New-Item -ItemType Directory -Force -Path (Join-Path $root $sub) | Out-Null
    }
    $files = @(
        'GpuVramHealth.ps1', 'Watch-GpuVram.ps1', 'Setup-GpuVramHealth.ps1',
        'Run-GpuVramHealthHidden.vbs', 'Run-WatchGpuVramHidden.vbs',
        'src\Core.ps1', 'src\SettingsDialog.ps1',
        'installer\InstallerCore.ps1', 'installer\Install-GpuVramHealth.ps1',
        'installer\Uninstall-GpuVramHealth.ps1', 'installer\Install-GpuVramHealthHidden.vbs',
        'installer\Uninstall-GpuVramHealthHidden.vbs',
        'README.md', 'LICENSE',
        'tests\Dummy.Tests.ps1', 'tools\Dummy.ps1'
    )
    foreach ($f in $files) {
        Set-Content -LiteralPath (Join-Path $root $f) -Value '# fake' -Encoding ASCII
    }
    # The two runtime scripts get single-line DryRun stubs that print the engine's
    # verification markers, so a fake source can pass dry-run verification on any
    # machine (CI has no GPU).
    Set-Content -LiteralPath (Join-Path $root 'GpuVramHealth.ps1') -Value 'param([switch]$DryRun); if ($DryRun) { Write-Output ''GPU-VRAM Health Snapshot (fake)'' }' -Encoding ASCII
    Set-Content -LiteralPath (Join-Path $root 'Watch-GpuVram.ps1') -Value 'param([switch]$DryRun); if ($DryRun) { Write-Output ''[watchdog] fake run'' }' -Encoding ASCII
    return $root
}

function Remove-GvhTree {
    param([string]$Path)
    if (-not [string]::IsNullOrWhiteSpace($Path) -and (Test-Path -LiteralPath $Path)) {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'Installer Path Helpers' {
    It 'normalizes a path to an absolute form ending in one separator' {
        $n = Get-GvhNormalizedPath 'C:\Install'
        Assert-Equal 'C:\Install\' $n
        $n2 = Get-GvhNormalizedPath 'C:\Install\'
        Assert-Equal 'C:\Install\' $n2
        Assert-Null (Get-GvhNormalizedPath '   ')
    }

    It 'detects strict containment but not equality' {
        Assert-True (Test-GvhPathIsUnder 'C:\Install\sub' 'C:\Install')
        Assert-False (Test-GvhPathIsUnder 'C:\Install' 'C:\Install')
        Assert-False (Test-GvhPathIsUnder 'C:\Other' 'C:\Install')
    }

    It 'detects conflicting paths that are equal or nested either way' {
        Assert-True (Test-GvhPathsConflict 'C:\Install' 'C:\Install')
        Assert-True (Test-GvhPathsConflict 'C:\Install' 'C:\Install\sub')
        Assert-True (Test-GvhPathsConflict 'C:\Install\sub' 'C:\Install')
        Assert-False (Test-GvhPathsConflict 'C:\Install' 'C:\Other')
    }

    It 'detects drive roots' {
        Assert-True (Test-GvhIsDriveRoot 'C:\')
        Assert-True (Test-GvhIsDriveRoot 'D:\')
        Assert-False (Test-GvhIsDriveRoot 'C:\Install')
        Assert-False (Test-GvhIsDriveRoot 'C:\Windows')
    }
}

Describe 'Installer Preflight' {
    It 'accepts Windows 10 and 11 builds and rejects older ones' {
        Assert-True (Test-GvhOsSupported -Build 10240)
        Assert-True (Test-GvhOsSupported -Build 22000)
        Assert-True (Test-GvhOsSupported -Build 26100)
        Assert-False (Test-GvhOsSupported -Build 7600)
        Assert-False (Test-GvhOsSupported -Build 9600)
    }

    It 'locates the built-in Windows PowerShell 5.1 launcher on this machine' {
        $p = Get-GvhWindowsPowerShellPath
        Assert-True (Test-Path -LiteralPath $p)
        Assert-True (Test-GvhPowerShell51Present)
    }

    It 'probes a writable target and rejects blank or null paths' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-writ-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $tmp | Out-Null
        try {
            Assert-True (Test-GvhTargetWritable $tmp)
            Assert-True (Test-GvhTargetWritable (Join-Path $tmp 'nested\deeper'))
            Assert-False (Test-GvhTargetWritable '')
            Assert-False (Test-GvhTargetWritable $null)
        } finally {
            Remove-GvhTree $tmp
        }
    }
}

Describe 'Install Target Validation' {
    It 'rejects a drive root target' {
        $reason = Test-GvhInstallTargetValid -TargetPath 'C:\' -SourceRoot 'C:\src' -DataDir 'C:\data' -SystemRoot 'C:\Windows'
        Assert-NotNull $reason
        Assert-Contains $reason 'drive root'
    }

    It 'rejects a system folder target' {
        $reason = Test-GvhInstallTargetValid -TargetPath 'C:\Windows' -SourceRoot 'C:\src' -DataDir 'C:\data' -SystemRoot 'C:\Windows'
        Assert-NotNull $reason
        Assert-Contains $reason 'system folder'
        $reason2 = Test-GvhInstallTargetValid -TargetPath 'C:\Windows\Temp' -SourceRoot 'C:\src' -DataDir 'C:\data' -SystemRoot 'C:\Windows'
        Assert-NotNull $reason2
    }

    It 'rejects a target inside the data directory' {
        $reason = Test-GvhInstallTargetValid -TargetPath 'C:\data\app' -SourceRoot 'C:\src' -DataDir 'C:\data' -SystemRoot 'C:\Windows'
        Assert-NotNull $reason
        Assert-Contains $reason 'data directory'
    }

    It 'rejects a target that contains the data directory' {
        # Uninstall deletes the recorded install folder recursively, so an ancestor
        # of the data directory (user profile, %LOCALAPPDATA%) must be rejected too.
        $base = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-anc-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $base | Out-Null
        try {
            $reason = Test-GvhInstallTargetValid -TargetPath $base -SourceRoot 'C:\src' -DataDir (Join-Path $base 'data') -SystemRoot 'C:\Windows'
            Assert-NotNull $reason
            Assert-Contains $reason 'contains the monitor data directory'
        } finally {
            Remove-GvhTree $base
        }
    }

    It 'rejects a target that overlaps the source root' {
        $reason = Test-GvhInstallTargetValid -TargetPath 'C:\src' -SourceRoot 'C:\src' -DataDir 'C:\data' -SystemRoot 'C:\Windows'
        Assert-NotNull $reason
        Assert-Contains $reason 'source folder'
        $reason2 = Test-GvhInstallTargetValid -TargetPath 'C:\src\sub' -SourceRoot 'C:\src' -DataDir 'C:\data' -SystemRoot 'C:\Windows'
        Assert-NotNull $reason2
    }

    It 'accepts a normal writable target under a temp folder' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-tgt-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $tmp | Out-Null
        try {
            $target = Join-Path $tmp 'Programs\GPU-VRAM Health Monitor'
            $reason = Test-GvhInstallTargetValid -TargetPath $target -SourceRoot (Join-Path $tmp 'srcroot') -DataDir (Join-Path $tmp 'data') -SystemRoot 'C:\Windows'
            Assert-Null $reason
        } finally {
            Remove-GvhTree $tmp
        }
    }
}

Describe 'Build Output Guard' {
    It 'rejects drive roots, system folders, the repository root, and ancestors of it' {
        # The build script deletes the output folder recursively before packing.
        $repo = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
        $r1 = Test-GvhBuildOutputDirAllowed -OutputDir ([System.IO.Path]::GetPathRoot($repo)) -RepoRoot $repo
        Assert-NotNull $r1
        Assert-Contains $r1 'drive root'
        $r6 = Test-GvhBuildOutputDirAllowed -OutputDir $env:SystemRoot -RepoRoot $repo
        Assert-NotNull $r6
        Assert-Contains $r6 'system folder'
        $r7 = Test-GvhBuildOutputDirAllowed -OutputDir (Join-Path $env:SystemRoot 'Temp') -RepoRoot $repo
        Assert-NotNull $r7
        Assert-Contains $r7 'system folder'
        $r2 = Test-GvhBuildOutputDirAllowed -OutputDir $repo -RepoRoot $repo
        Assert-NotNull $r2
        Assert-Contains $r2 'repository root'
        $parent = Split-Path -Parent $repo
        $r3 = Test-GvhBuildOutputDirAllowed -OutputDir $parent -RepoRoot $repo
        Assert-NotNull $r3
        Assert-Contains $r3 'contains the repository root'
        $r4 = Test-GvhBuildOutputDirAllowed -OutputDir (Join-Path $repo 'dist') -RepoRoot $repo
        Assert-Null $r4
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-out-' + [guid]::NewGuid().ToString('N'))
        $r5 = Test-GvhBuildOutputDirAllowed -OutputDir $tmp -RepoRoot $repo
        Assert-Null $r5
    }
}

Describe 'Payload Allowlist' {
    It 'lists the expected runtime payload files' {
        $allow = @(Get-GvhPayloadAllowlist)
        Assert-Equal 13 $allow.Count
        Assert-True ($allow -contains 'GpuVramHealth.ps1')
        Assert-True ($allow -contains 'src\Core.ps1')
        Assert-True ($allow -contains 'installer\InstallerCore.ps1')
        Assert-True ($allow -contains 'README.md')
        Assert-True ($allow -contains 'LICENSE')
        Assert-False ($allow -contains 'Setup-GpuVramHealth.ps1')
        Assert-False ($allow -contains 'config.example.json')
    }

    It 'finds no missing or unexpected files in a complete fake source root' {
        $root = New-GvhFakeSourceRoot
        try {
            $missing = @(Get-GvhMissingPayloadFiles $root)
            Assert-Equal 0 $missing.Count
            $unexpected = @(Test-GvhRuntimeFilesAllowed $root)
            Assert-Equal 0 $unexpected.Count
        } finally {
            Remove-GvhTree $root
        }
    }

    It 'flags a stray runtime script and reports a missing allowlist file' {
        $root = New-GvhFakeSourceRoot
        try {
            Set-Content -LiteralPath (Join-Path $root 'src\Extra.ps1') -Value '# stray' -Encoding ASCII
            $unexpected = @(Test-GvhRuntimeFilesAllowed $root)
            Assert-Equal 1 $unexpected.Count
            Assert-Equal 'src/Extra.ps1' $unexpected[0]
            Remove-Item -LiteralPath (Join-Path $root 'src\Extra.ps1') -Force
            Remove-Item -LiteralPath (Join-Path $root 'Watch-GpuVram.ps1') -Force
            $missing = @(Get-GvhMissingPayloadFiles $root)
            Assert-Equal 1 $missing.Count
            Assert-Equal 'Watch-GpuVram.ps1' $missing[0]
        } finally {
            Remove-GvhTree $root
        }
    }

    It 'never scans tests or tools folders as runtime roots' {
        $root = New-GvhFakeSourceRoot
        try {
            $scanned = @(Get-GvhRuntimeRootFiles $root)
            foreach ($s in $scanned) {
                Assert-False ($s.StartsWith('tests/'))
                Assert-False ($s.StartsWith('tools/'))
            }
            Assert-True ($scanned -contains 'GpuVramHealth.ps1')
            Assert-True ($scanned -contains 'src/Core.ps1')
            Assert-True ($scanned -contains 'installer/InstallerCore.ps1')
            Assert-True ($scanned -contains 'Setup-GpuVramHealth.ps1')
        } finally {
            Remove-GvhTree $root
        }
    }
}

Describe 'Install Manifest' {
    It 'round-trips a manifest to disk as UTF-8 without a BOM' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-man-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $tmp | Out-Null
        try {
            $mPath = Join-Path $tmp 'install.json'
            $m = New-GvhInstallManifest -InstallDir 'C:\Install\App' -DesktopShortcut $true -StartMenu $true -WatchdogEnabled $true -WatchdogIntervalMinutes 7 -AutoStart $false -Version '9.9.9'
            Write-GvhInstallManifest -Manifest $m -ManifestPath $mPath
            $bytes = [System.IO.File]::ReadAllBytes($mPath)
            $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
            Assert-False $hasBom 'install.json must not have a UTF-8 BOM.'
            $loaded = Read-GvhInstallManifest -ManifestPath $mPath
            Assert-NotNull $loaded
            Assert-Equal 1 ([int](Get-GvhJsonProp $loaded 'schemaVersion'))
            Assert-Equal '9.9.9' ([string](Get-GvhJsonProp $loaded 'version'))
            Assert-Equal 'C:\Install\App' ([string](Get-GvhJsonProp $loaded 'installDir'))
            $comp = Get-GvhJsonProp $loaded 'components'
            Assert-Equal 7 ([int](Get-GvhJsonProp $comp 'watchdogIntervalMinutes'))
            Assert-True ([bool](Get-GvhJsonProp $comp 'desktopShortcut'))
            Assert-False ([bool](Get-GvhJsonProp $comp 'autoStart'))
        } finally {
            Remove-GvhTree $tmp
        }
    }

    It 'returns null for a missing or corrupt manifest' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-man2-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $tmp | Out-Null
        try {
            $missing = Join-Path $tmp 'nope.json'
            Assert-Null (Read-GvhInstallManifest -ManifestPath $missing)
            $bad = Join-Path $tmp 'bad.json'
            Set-Content -LiteralPath $bad -Value '{ not json' -Encoding ASCII
            Assert-Null (Read-GvhInstallManifest -ManifestPath $bad)
        } finally {
            Remove-GvhTree $tmp
        }
    }

    It 'trusts a manifest whose install folder holds the sentinel files' {
        $root = New-GvhFakeSourceRoot
        try {
            $installDir = Join-Path $root 'installed'
            New-Item -ItemType Directory -Force -Path (Join-Path $installDir 'src') | Out-Null
            Set-Content -LiteralPath (Join-Path $installDir 'GpuVramHealth.ps1') -Value '# s' -Encoding ASCII
            Set-Content -LiteralPath (Join-Path $installDir 'src\Core.ps1') -Value '# s' -Encoding ASCII
            $m = New-GvhInstallManifest -InstallDir $installDir
            $srcRoot = Join-Path $root 'srcroot'
            $dataDir = Join-Path $root 'data'
            $res = Test-GvhManifestTrusted -Manifest $m -SourceRoot $srcRoot -DataDir $dataDir -SystemRoot 'C:\Windows'
            Assert-True $res.Trusted
            Assert-Equal '' $res.Reason
        } finally {
            Remove-GvhTree $root
        }
    }

    It 'rejects manifests with bad schema, empty folder, unsafe folder, or missing sentinels' {
        $root = New-GvhFakeSourceRoot
        try {
            $srcRoot = Join-Path $root 'srcroot'
            $dataDir = Join-Path $root 'data'

            $nullRes = Test-GvhManifestTrusted -Manifest $null -SourceRoot $srcRoot -DataDir $dataDir -SystemRoot 'C:\Windows'
            Assert-False $nullRes.Trusted

            $badSchema = New-GvhInstallManifest -InstallDir 'C:\Install\App'
            $badSchema.schemaVersion = 999
            $r1 = Test-GvhManifestTrusted -Manifest $badSchema -SourceRoot $srcRoot -DataDir $dataDir -SystemRoot 'C:\Windows'
            Assert-False $r1.Trusted
            Assert-Contains $r1.Reason 'unknown format'

            $emptyDir = New-GvhInstallManifest -InstallDir 'C:\Install\App'
            $emptyDir.installDir = ''
            $r2 = Test-GvhManifestTrusted -Manifest $emptyDir -SourceRoot $srcRoot -DataDir $dataDir -SystemRoot 'C:\Windows'
            Assert-False $r2.Trusted

            $driveRoot = New-GvhInstallManifest -InstallDir 'C:\'
            $r3 = Test-GvhManifestTrusted -Manifest $driveRoot -SourceRoot $srcRoot -DataDir $dataDir -SystemRoot 'C:\Windows'
            Assert-False $r3.Trusted
            Assert-Contains $r3.Reason 'drive root'

            $sysFolder = New-GvhInstallManifest -InstallDir 'C:\Windows'
            $r4 = Test-GvhManifestTrusted -Manifest $sysFolder -SourceRoot $srcRoot -DataDir $dataDir -SystemRoot 'C:\Windows'
            Assert-False $r4.Trusted

            $inData = New-GvhInstallManifest -InstallDir (Join-Path $dataDir 'app')
            $r5 = Test-GvhManifestTrusted -Manifest $inData -SourceRoot $srcRoot -DataDir $dataDir -SystemRoot 'C:\Windows'
            Assert-False $r5.Trusted
            Assert-Contains $r5.Reason 'data directory'

            $overlap = New-GvhInstallManifest -InstallDir $srcRoot
            $r6 = Test-GvhManifestTrusted -Manifest $overlap -SourceRoot $srcRoot -DataDir $dataDir -SystemRoot 'C:\Windows'
            Assert-False $r6.Trusted
            Assert-Contains $r6.Reason 'source folder'

            $noSentinels = New-GvhInstallManifest -InstallDir (Join-Path $root 'empty-install')
            New-Item -ItemType Directory -Force -Path (Join-Path $root 'empty-install') | Out-Null
            $r7 = Test-GvhManifestTrusted -Manifest $noSentinels -SourceRoot $srcRoot -DataDir $dataDir -SystemRoot 'C:\Windows'
            Assert-False $r7.Trusted
            Assert-Contains $r7.Reason 'missing'
        } finally {
            Remove-GvhTree $root
        }
    }

    It 'rejects a manifest whose install folder contains the data directory' {
        # Same two-direction rule as install-target validation: uninstall deletes
        # the recorded folder recursively, so an ancestor of the data directory can
        # never be trusted.
        $root = New-GvhFakeSourceRoot
        try {
            $srcRoot = Join-Path $root 'srcroot'
            $dataDir = Join-Path $root 'data'
            $ancestor = New-GvhInstallManifest -InstallDir $root
            $r = Test-GvhManifestTrusted -Manifest $ancestor -SourceRoot $srcRoot -DataDir $dataDir -SystemRoot 'C:\Windows'
            Assert-False $r.Trusted
            Assert-Contains $r.Reason 'contains the monitor data directory'
        } finally {
            Remove-GvhTree $root
        }
    }

    It 'rejects a non-numeric schema version without throwing' {
        $root = New-GvhFakeSourceRoot
        try {
            $srcRoot = Join-Path $root 'srcroot'
            $dataDir = Join-Path $root 'data'
            $text = New-GvhInstallManifest -InstallDir 'C:\Install\App'
            $text.schemaVersion = 'abc'
            $r1 = Test-GvhManifestTrusted -Manifest $text -SourceRoot $srcRoot -DataDir $dataDir -SystemRoot 'C:\Windows'
            Assert-False $r1.Trusted
            Assert-Contains $r1.Reason 'unknown format'
            $float = New-GvhInstallManifest -InstallDir 'C:\Install\App'
            $float.schemaVersion = 1.5
            $r2 = Test-GvhManifestTrusted -Manifest $float -SourceRoot $srcRoot -DataDir $dataDir -SystemRoot 'C:\Windows'
            Assert-False $r2.Trusted
            Assert-Contains $r2.Reason 'unknown format'
        } finally {
            Remove-GvhTree $root
        }
    }
}

Describe 'Settings Baseline and Dirty Detection' {
    It 'reports missing, corrupt, valid, and partial config states' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-set-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $tmp | Out-Null
        try {
            $missing = Join-Path $tmp 'missing.json'
            $b0 = Get-GvhSettingsBaseline -ConfigPath $missing
            Assert-Equal 'missing' $b0.State
            Assert-Equal 85 $b0.Warn
            Assert-Equal 92 $b0.Critical
            Assert-Equal 1536 $b0.MinFree

            $corrupt = Join-Path $tmp 'corrupt.json'
            Set-Content -LiteralPath $corrupt -Value '{ not json' -Encoding ASCII
            $b1 = Get-GvhSettingsBaseline -ConfigPath $corrupt
            Assert-Equal 'corrupt' $b1.State
            Assert-Equal 85 $b1.Warn

            $valid = Join-Path $tmp 'valid.json'
            Set-Content -LiteralPath $valid -Value '{"warnUsedPercent":80,"criticalUsedPercent":94,"minFreeMiBWarning":2048}' -Encoding ASCII
            $b2 = Get-GvhSettingsBaseline -ConfigPath $valid
            Assert-Equal 'valid' $b2.State
            Assert-Equal 80 $b2.Warn
            Assert-Equal 94 $b2.Critical
            Assert-Equal 2048 $b2.MinFree

            $partial = Join-Path $tmp 'partial.json'
            Set-Content -LiteralPath $partial -Value '{"warnUsedPercent":70}' -Encoding ASCII
            $b3 = Get-GvhSettingsBaseline -ConfigPath $partial
            Assert-Equal 'valid' $b3.State
            Assert-Equal 70 $b3.Warn
            Assert-Equal 92 $b3.Critical
            Assert-Equal 1536 $b3.MinFree
        } finally {
            Remove-GvhTree $tmp
        }
    }

    It 'clamps wizard initial settings into control ranges' {
        $baseline = [PSCustomObject]@{ State = 'valid'; Warn = 5; Critical = 95; MinFree = -5 }
        $w = Get-GvhWizardInitialSettings -Baseline $baseline -Interval 5
        Assert-Equal 10 $w.Warn
        Assert-Equal 95 $w.Critical
        Assert-Equal 0 $w.MinFree
        Assert-False $w.MigratedCritical
    }

    It 'migrates critical above warn when the raw config had critical <= warn' {
        $baseline = [PSCustomObject]@{ State = 'valid'; Warn = 90; Critical = 90; MinFree = 1536 }
        $w = Get-GvhWizardInitialSettings -Baseline $baseline -Interval 5
        Assert-Equal 90 $w.Warn
        Assert-Equal 91 $w.Critical
        Assert-True $w.MigratedCritical

        $capped = [PSCustomObject]@{ State = 'valid'; Warn = 99; Critical = 99; MinFree = 1536 }
        $w2 = Get-GvhWizardInitialSettings -Baseline $capped -Interval 5
        Assert-Equal 100 $w2.Critical
        Assert-True $w2.MigratedCritical
    }

    It 'flags only the config fields that actually changed' {
        $baseline = [PSCustomObject]@{ State = 'valid'; Warn = 85; Critical = 92; MinFree = 1536 }
        $same = [PSCustomObject]@{ Warn = 85; Critical = 92; MinFree = 1536 }
        $d0 = Test-GvhSettingsDirty -Baseline $baseline -Wizard $same
        Assert-False $d0.AnyConfigChanged

        $changed = [PSCustomObject]@{ Warn = 80; Critical = 92; MinFree = 1536 }
        $d1 = Test-GvhSettingsDirty -Baseline $baseline -Wizard $changed
        Assert-True $d1.WarnChanged
        Assert-False $d1.CriticalChanged
        Assert-False $d1.MinFreeChanged
        Assert-True $d1.AnyConfigChanged

        $migrated = [PSCustomObject]@{ Warn = 90; Critical = 91; MinFree = 1536 }
        $mb = [PSCustomObject]@{ State = 'valid'; Warn = 90; Critical = 90; MinFree = 1536 }
        $d2 = Test-GvhSettingsDirty -Baseline $mb -Wizard $migrated
        Assert-True $d2.CriticalChanged
    }

    It 'validates ranges and the critical-greater-than-warning rule' {
        $ok = @(Test-GvhSettingsValid -Warn 85 -Critical 92 -MinFree 1536 -Interval 5)
        Assert-Equal 0 $ok.Count

        $lowWarn = @(Test-GvhSettingsValid -Warn 5 -Critical 92 -MinFree 1536 -Interval 5)
        Assert-Equal 1 $lowWarn.Count
        Assert-Contains $lowWarn[0] 'warning level'

        $crossField = @(Test-GvhSettingsValid -Warn 90 -Critical 90 -MinFree 1536 -Interval 5)
        Assert-Equal 1 $crossField.Count
        Assert-Contains $crossField[0] 'higher than the warning'

        $badInterval = @(Test-GvhSettingsValid -Warn 85 -Critical 92 -MinFree 1536 -Interval 61)
        Assert-Equal 1 $badInterval.Count

        $many = @(Test-GvhSettingsValid -Warn 5 -Critical 5 -MinFree -1 -Interval 0)
        Assert-True ($many.Count -ge 4)
    }
}

Describe 'ISO Duration Parsing' {
    It 'converts task scheduler durations to whole minutes' {
        Assert-Equal 5 (ConvertFrom-GvhIsoDurationToMinutes 'PT5M')
        Assert-Equal 7 (ConvertFrom-GvhIsoDurationToMinutes 'PT7M')
        Assert-Equal 60 (ConvertFrom-GvhIsoDurationToMinutes 'PT1H')
        Assert-Equal 90 (ConvertFrom-GvhIsoDurationToMinutes 'PT1H30M')
        Assert-Equal 1440 (ConvertFrom-GvhIsoDurationToMinutes 'P1D')
        Assert-Null (ConvertFrom-GvhIsoDurationToMinutes '')
        Assert-Null (ConvertFrom-GvhIsoDurationToMinutes 'garbage')
    }
}

Describe 'Shortcut Generation' {
    It 'builds the expected shortcut paths and launcher targets' {
        $p = Get-GvhShortcutPaths -InstallDir 'C:\Install' -DesktopDir 'C:\Desktop' -ProgramsDir 'C:\Programs' -StartupDir 'C:\Startup'
        Assert-Equal 'C:\Desktop\GPU-VRAM Health Monitor.lnk' $p.DesktopShortcut
        Assert-Equal 'C:\Programs\GPU-VRAM Health Monitor' $p.StartMenuDir
        Assert-Equal 'C:\Programs\GPU-VRAM Health Monitor\GPU-VRAM Health Monitor.lnk' $p.StartMenuAppShortcut
        Assert-Equal 'C:\Programs\GPU-VRAM Health Monitor\Uninstall GPU-VRAM Health Monitor.lnk' $p.StartMenuUninstallShortcut
        Assert-Equal 'C:\Startup\GPU-VRAM Health Monitor.lnk' $p.AutoStartShortcut
        Assert-Equal 'C:\Install\Run-GpuVramHealthHidden.vbs' $p.GuiLauncher
        Assert-Equal 'C:\Install\Run-WatchGpuVramHidden.vbs' $p.WatchLauncher
        Assert-Equal 'C:\Install\installer\Uninstall-GpuVramHealthHidden.vbs' $p.UninstallLauncher
    }

    It 'creates and removes a real .lnk with the correct target and arguments' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-lnk-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $tmp | Out-Null
        try {
            $lnk = Join-Path $tmp 'test.lnk'
            New-GvhShortcutFile -Path $lnk -TargetPath 'C:\Windows\System32\wscript.exe' -Arguments '//B //Nologo "C:\x\a.vbs"' -WorkingDirectory 'C:\x' -Description 'desc'
            Assert-True (Test-Path -LiteralPath $lnk)
            $shell = New-Object -ComObject WScript.Shell
            $sc = $shell.CreateShortcut($lnk)
            Assert-Equal 'C:\Windows\System32\wscript.exe' $sc.TargetPath
            Assert-Equal '//B //Nologo "C:\x\a.vbs"' $sc.Arguments
            Assert-Equal 'C:\x' $sc.WorkingDirectory
            Assert-Equal 'desc' $sc.Description
            [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
            Assert-True (Remove-GvhShortcutFile $lnk)
            Assert-False (Test-Path -LiteralPath $lnk)
            Assert-False (Remove-GvhShortcutFile $lnk)
        } finally {
            Remove-GvhTree $tmp
        }
    }
}

Describe 'Watchdog Task Components' {
    It 'builds the task with the exact preserved settings' {
        $launcher = 'C:\Install\Run-WatchGpuVramHidden.vbs'
        $c = New-GvhWatchdogTaskComponents -WatchLauncher $launcher -IntervalMinutes 5
        $wscript = Get-GvhWScriptPath
        Assert-Equal $wscript $c.Action.Execute
        Assert-Equal ('//B //Nologo "' + $launcher + '"') $c.Action.Arguments
        Assert-Equal 'PT5M' ([string]$c.Trigger.Repetition.Interval)
        Assert-Equal 'P3650D' ([string]$c.Trigger.Repetition.Duration)
        Assert-Equal 'Interactive' ([string]$c.Principal.LogonType)
        Assert-Equal 'Limited' ([string]$c.Principal.RunLevel)
        Assert-Equal 'IgnoreNew' ([string]$c.Settings.MultipleInstances)
        Assert-Equal 4 ([int]$c.Settings.Priority)
        Assert-Equal 'PT2M' ([string]$c.Settings.ExecutionTimeLimit)
        Assert-False ([bool]$c.Settings.DisallowStartIfOnBatteries)
        Assert-False ([bool]$c.Settings.StopIfGoingOnBatteries)
        Assert-True ([bool]$c.Settings.StartWhenAvailable)
        Assert-Equal 5 $c.IntervalMinutes
    }

    It 'rejects out-of-range intervals' {
        Assert-Throws { New-GvhWatchdogTaskComponents -WatchLauncher 'C:\x\a.vbs' -IntervalMinutes 0 }
        Assert-Throws { New-GvhWatchdogTaskComponents -WatchLauncher 'C:\x\a.vbs' -IntervalMinutes 61 }
    }

    It 'throws on simulated registration failure without registering a task' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-fail-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $tmp | Out-Null
        $probeTask = 'GvhUnitTest-ShouldNotExist-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
        try {
            $fakeLauncher = Join-Path $tmp 'Run-WatchGpuVramHidden.vbs'
            Set-Content -LiteralPath $fakeLauncher -Value "' fake" -Encoding ASCII
            Assert-Throws { Install-GvhWatchdogTask -WatchLauncher $fakeLauncher -IntervalMinutes 5 -TaskName $probeTask -SimulateTaskFailure }
            Assert-Null (Get-ScheduledTask -TaskName $probeTask -ErrorAction SilentlyContinue)
        } finally {
            Uninstall-GvhWatchdogTask -TaskName $probeTask -ErrorAction SilentlyContinue | Out-Null
            Remove-GvhTree $tmp
        }
    }
}

Describe 'Rollback Journal' {
    It 'runs undo actions in reverse order and reports success' {
        $script:GvhRollbackTestLog = New-Object System.Collections.Generic.List[string]
        $j = New-GvhRollbackJournal
        Add-GvhRollbackAction -Journal $j -Name 'first' -Undo { $script:GvhRollbackTestLog.Add('first') }
        Add-GvhRollbackAction -Journal $j -Name 'second' -Undo { $script:GvhRollbackTestLog.Add('second') }
        Add-GvhRollbackAction -Journal $j -Name 'third' -Undo { $script:GvhRollbackTestLog.Add('third') }
        $res = Invoke-GvhRollback -Journal $j
        Assert-True $res.Success
        Assert-Equal 3 (@($res.Restored).Count)
        Assert-Equal 0 (@($res.Failed).Count)
        Assert-Equal 'third' $script:GvhRollbackTestLog[0]
        Assert-Equal 'second' $script:GvhRollbackTestLog[1]
        Assert-Equal 'first' $script:GvhRollbackTestLog[2]
    }

    It 'collects a failing undo action and still runs the rest' {
        $script:GvhRollbackTestLog2 = New-Object System.Collections.Generic.List[string]
        $j = New-GvhRollbackJournal
        Add-GvhRollbackAction -Journal $j -Name 'ok-one' -Undo { $script:GvhRollbackTestLog2.Add('ok-one') }
        Add-GvhRollbackAction -Journal $j -Name 'boom' -Undo { throw 'boom failure' }
        Add-GvhRollbackAction -Journal $j -Name 'ok-two' -Undo { $script:GvhRollbackTestLog2.Add('ok-two') }
        $res = Invoke-GvhRollback -Journal $j
        Assert-False $res.Success
        Assert-Equal 1 (@($res.Failed).Count)
        Assert-Contains $res.Failed[0] 'boom failure'
        Assert-Equal 2 (@($res.Restored).Count)
        Assert-Equal 'ok-two' $script:GvhRollbackTestLog2[0]
        Assert-Equal 'ok-one' $script:GvhRollbackTestLog2[1]
    }
}

Describe 'Install Engine' {
    It 'copies exactly the allowlist payload into the target folder' {
        $root = New-GvhFakeSourceRoot
        $target = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-copy-' + [guid]::NewGuid().ToString('N'))
        try {
            Copy-GvhPayload -SourceRoot $root -TargetDir $target
            foreach ($rel in @(Get-GvhPayloadAllowlist)) {
                Assert-True (Test-Path -LiteralPath (Join-Path $target $rel) -PathType Leaf) ('missing payload copy: ' + $rel)
            }
            # The developer helper and the fake test/tool files must never be copied.
            Assert-False (Test-Path -LiteralPath (Join-Path $target 'Setup-GpuVramHealth.ps1'))
            Assert-False (Test-Path -LiteralPath (Join-Path $target 'tests'))
            Assert-False (Test-Path -LiteralPath (Join-Path $target 'tools'))
        } finally {
            Remove-GvhTree $root
            Remove-GvhTree $target
        }
    }

    It 'reports missing scripts when the install folder has no payload' {
        $empty = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-empty-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $empty | Out-Null
        try {
            $problems = @(Invoke-GvhDryRunVerification -TargetDir $empty)
            Assert-Equal 2 $problems.Count
            Assert-Contains $problems[0] 'missing'
            Assert-Contains $problems[1] 'missing'
        } finally {
            Remove-GvhTree $empty
        }
    }

    It 'reads the child exit code correctly through the hidden verification launch' {
        # Fake payload scripts that print the exact markers Invoke-GvhDryRunVerification
        # expects. This proves the Start-Process exit-code path (handle materialization)
        # on any machine, including CI runners with no readable GPU.
        $fake = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-verify-fake-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $fake | Out-Null
        try {
            Set-Content -LiteralPath (Join-Path $fake 'GpuVramHealth.ps1') -Value "Write-Output 'GPU-VRAM Health Snapshot (fake)'" -Encoding ASCII
            Set-Content -LiteralPath (Join-Path $fake 'Watch-GpuVram.ps1') -Value "Write-Output '[watchdog] fake check ok'" -Encoding ASCII
            $problems = @(Invoke-GvhDryRunVerification -TargetDir $fake -TimeoutSeconds 60)
            Assert-Equal 0 $problems.Count ('unexpected problems: ' + ($problems -join ' | '))
        } finally {
            Remove-GvhTree $fake
        }
    }

    It 'removes every artifact a failed fresh install created, including shortcuts' {
        # The injected failure hits task registration, after shortcuts were created.
        # Rollback must remove only what this run created: the shortcuts, the empty
        # Start Menu folder, and the copied install folder. The real watchdog task
        # name is never touched because the seam throws before registration.
        $src = New-GvhFakeSourceRoot
        $base = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-rb-' + [guid]::NewGuid().ToString('N'))
        try {
            $target = Join-Path $base 'install'
            $dataDir = Join-Path $base 'data'
            $desktopDir = Join-Path $base 'desktop'
            $programsDir = Join-Path $base 'programs'
            $startupDir = Join-Path $base 'startup'
            # The target is deliberately NOT pre-created: a fresh install creates it,
            # so rollback must remove it entirely.
            foreach ($d in @($dataDir, $desktopDir, $programsDir, $startupDir)) {
                New-Item -ItemType Directory -Force -Path $d | Out-Null
            }
            $paths = Get-GvhShortcutPaths -InstallDir $target -DesktopDir $desktopDir -ProgramsDir $programsDir -StartupDir $startupDir
            $res = Install-GvhFromSource -SourceRoot $src -TargetDir $target -DesktopShortcut $true -StartMenu $true -BackgroundChecks $true -AutoStart $true -DataDir $dataDir -DesktopDir $desktopDir -ProgramsDir $programsDir -StartupDir $startupDir -SimulateTaskFailure
            Assert-True (-not $res.Success) 'the injected failure must fail the install'
            Assert-Contains $res.Error 'Simulated'
            Assert-True $res.RollbackSuccess ('rollback failed: ' + ($res.RollbackFailed -join '; '))
            Assert-False (Test-Path -LiteralPath $paths.DesktopShortcut) 'desktop shortcut created by the run must be removed'
            Assert-False (Test-Path -LiteralPath $paths.StartMenuAppShortcut) 'start menu app shortcut must be removed'
            Assert-False (Test-Path -LiteralPath $paths.StartMenuUninstallShortcut) 'start menu uninstall shortcut must be removed'
            Assert-False (Test-Path -LiteralPath $paths.AutoStartShortcut) 'auto-start shortcut must be removed'
            Assert-False (Test-Path -LiteralPath $paths.StartMenuDir) 'empty start menu folder created by the run must be removed'
            Assert-False (Test-Path -LiteralPath $target) 'install folder created by the run must be removed'
        } finally {
            Remove-GvhTree $src
            Remove-GvhTree $base
        }
    }

    It 'keeps unrelated content when a pre-existing target folder fails a fresh install' {
        # The user may pick a folder that already exists. Rollback must remove only
        # the payload files this run copied, never unrelated user content.
        $src = New-GvhFakeSourceRoot
        $base = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-rb2-' + [guid]::NewGuid().ToString('N'))
        try {
            $target = Join-Path $base 'install'
            New-Item -ItemType Directory -Force -Path $target | Out-Null
            $unrelated = Join-Path $target 'keep-me.txt'
            Set-Content -LiteralPath $unrelated -Value 'user content' -Encoding ASCII
            $dataDir = Join-Path $base 'data'
            $desktopDir = Join-Path $base 'desktop'
            $programsDir = Join-Path $base 'programs'
            $startupDir = Join-Path $base 'startup'
            foreach ($d in @($dataDir, $desktopDir, $programsDir, $startupDir)) {
                New-Item -ItemType Directory -Force -Path $d | Out-Null
            }
            $res = Install-GvhFromSource -SourceRoot $src -TargetDir $target -DesktopShortcut $false -StartMenu $false -BackgroundChecks $true -AutoStart $false -DataDir $dataDir -DesktopDir $desktopDir -ProgramsDir $programsDir -StartupDir $startupDir -SimulateTaskFailure
            Assert-True (-not $res.Success) 'the injected failure must fail the install'
            Assert-True $res.RollbackSuccess ('rollback failed: ' + ($res.RollbackFailed -join '; '))
            Assert-True (Test-Path -LiteralPath $target) 'the pre-existing folder must survive'
            Assert-True (Test-Path -LiteralPath $unrelated) 'unrelated user content must survive'
            Assert-False (Test-Path -LiteralPath (Join-Path $target 'GpuVramHealth.ps1')) 'copied payload files must be removed'
            Assert-False (Test-Path -LiteralPath (Join-Path $target 'src')) 'copied subfolders must be removed'
        } finally {
            Remove-GvhTree $src
            Remove-GvhTree $base
        }
    }

    It 'rolls back a partial copy when the copy step fails' {
        # The undo actions are registered before the copy runs, so a failure
        # mid-copy still restores the previous install or removes the partial one.
        $src = New-GvhFakeSourceRoot
        $base = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-rb3-' + [guid]::NewGuid().ToString('N'))
        $base2 = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-rb4-' + [guid]::NewGuid().ToString('N'))
        try {
            # Fresh case: the run-created folder must be removed entirely.
            $target = Join-Path $base 'install'
            $dataDir = Join-Path $base 'data'
            $desktopDir = Join-Path $base 'desktop'
            $programsDir = Join-Path $base 'programs'
            $startupDir = Join-Path $base 'startup'
            foreach ($d in @($dataDir, $desktopDir, $programsDir, $startupDir)) {
                New-Item -ItemType Directory -Force -Path $d | Out-Null
            }
            $res = Install-GvhFromSource -SourceRoot $src -TargetDir $target -DesktopShortcut $false -StartMenu $false -BackgroundChecks $true -AutoStart $false -DataDir $dataDir -DesktopDir $desktopDir -ProgramsDir $programsDir -StartupDir $startupDir -SimulateCopyFailure
            Assert-True (-not $res.Success) 'the injected copy failure must fail the install'
            Assert-Contains $res.Error 'Simulated payload copy failure'
            Assert-True $res.RollbackSuccess ('rollback failed: ' + ($res.RollbackFailed -join '; '))
            Assert-False (Test-Path -LiteralPath $target) 'partial copy folder created by the run must be removed'

            # Upgrade case: the previous install must come back byte-for-byte.
            $target2 = Join-Path $base2 'install'
            $dataDir2 = Join-Path $base2 'data'
            $desktopDir2 = Join-Path $base2 'desktop'
            $programsDir2 = Join-Path $base2 'programs'
            $startupDir2 = Join-Path $base2 'startup'
            New-Item -ItemType Directory -Force -Path $target2, (Join-Path $target2 'src'), $dataDir2, $desktopDir2, $programsDir2, $startupDir2 | Out-Null
            Set-Content -LiteralPath (Join-Path $target2 'GpuVramHealth.ps1') -Value '# old' -Encoding ASCII
            Set-Content -LiteralPath (Join-Path $target2 'src\Core.ps1') -Value '# old core' -Encoding ASCII
            Set-Content -LiteralPath (Join-Path $target2 'keep-me.txt') -Value 'user content' -Encoding ASCII
            $manifest = New-GvhInstallManifest -InstallDir $target2 -DesktopShortcut $true -StartMenu $true -WatchdogEnabled $true -WatchdogIntervalMinutes 5 -AutoStart $false -Version '1.0.0'
            Write-GvhInstallManifest -Manifest $manifest -ManifestPath (Join-Path $dataDir2 'install.json')
            $res2 = Install-GvhFromSource -SourceRoot $src -TargetDir $target2 -DesktopShortcut $false -StartMenu $false -BackgroundChecks $true -AutoStart $false -DataDir $dataDir2 -DesktopDir $desktopDir2 -ProgramsDir $programsDir2 -StartupDir $startupDir2 -SimulateCopyFailure
            Assert-True $res2.IsUpgrade 'the pre-existing install must be detected as an upgrade'
            Assert-True (-not $res2.Success) 'the injected copy failure must fail the install'
            Assert-True $res2.RollbackSuccess ('rollback failed: ' + ($res2.RollbackFailed -join '; '))
            Assert-True (Test-Path -LiteralPath (Join-Path $target2 'keep-me.txt')) 'unrelated previous content must be restored'
            Assert-Equal '# old' ((Get-Content -LiteralPath (Join-Path $target2 'GpuVramHealth.ps1') -Raw).Trim()) 'the previous file must be restored byte-for-byte'
        } finally {
            Remove-GvhTree $src
            Remove-GvhTree $base
            Remove-GvhTree $base2
        }
    }

    It 'rolls back shortcuts created before a shortcut failure' {
        $src = New-GvhFakeSourceRoot
        $base = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-rb5-' + [guid]::NewGuid().ToString('N'))
        $base2 = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-rb6-' + [guid]::NewGuid().ToString('N'))
        try {
            # Fresh case: the first shortcut fails; everything the run created goes.
            $target = Join-Path $base 'install'
            $dataDir = Join-Path $base 'data'
            $desktopDir = Join-Path $base 'desktop'
            $programsDir = Join-Path $base 'programs'
            $startupDir = Join-Path $base 'startup'
            foreach ($d in @($dataDir, $desktopDir, $programsDir, $startupDir)) {
                New-Item -ItemType Directory -Force -Path $d | Out-Null
            }
            $paths = Get-GvhShortcutPaths -InstallDir $target -DesktopDir $desktopDir -ProgramsDir $programsDir -StartupDir $startupDir
            $res = Install-GvhFromSource -SourceRoot $src -TargetDir $target -DesktopShortcut $true -StartMenu $true -BackgroundChecks $true -AutoStart $true -DataDir $dataDir -DesktopDir $desktopDir -ProgramsDir $programsDir -StartupDir $startupDir -SimulateShortcutFailure
            Assert-True (-not $res.Success) 'the injected shortcut failure must fail the install'
            Assert-Contains $res.Error 'Simulated shortcut'
            Assert-True $res.RollbackSuccess ('rollback failed: ' + ($res.RollbackFailed -join '; '))
            Assert-False (Test-Path -LiteralPath $paths.DesktopShortcut) 'the shortcut created before the failure must be removed'
            Assert-False (Test-Path -LiteralPath $paths.StartMenuAppShortcut) 'later shortcuts must never have been created'
            Assert-False (Test-Path -LiteralPath $target) 'the run-created install folder must be removed'

            # Upgrade case: a pre-existing desktop shortcut must come back.
            $target2 = Join-Path $base2 'install'
            $dataDir2 = Join-Path $base2 'data'
            $desktopDir2 = Join-Path $base2 'desktop'
            $programsDir2 = Join-Path $base2 'programs'
            $startupDir2 = Join-Path $base2 'startup'
            New-Item -ItemType Directory -Force -Path $target2, (Join-Path $target2 'src'), $dataDir2, $desktopDir2, $programsDir2, $startupDir2 | Out-Null
            Set-Content -LiteralPath (Join-Path $target2 'GpuVramHealth.ps1') -Value '# old' -Encoding ASCII
            Set-Content -LiteralPath (Join-Path $target2 'src\Core.ps1') -Value '# old core' -Encoding ASCII
            $manifest = New-GvhInstallManifest -InstallDir $target2 -DesktopShortcut $true -StartMenu $true -WatchdogEnabled $true -WatchdogIntervalMinutes 5 -AutoStart $false -Version '1.0.0'
            Write-GvhInstallManifest -Manifest $manifest -ManifestPath (Join-Path $dataDir2 'install.json')
            $paths2 = Get-GvhShortcutPaths -InstallDir $target2 -DesktopDir $desktopDir2 -ProgramsDir $programsDir2 -StartupDir $startupDir2
            $wscript = Get-GvhWScriptPath
            New-GvhShortcutFile -Path $paths2.DesktopShortcut -TargetPath $wscript -Arguments '//B //Nologo "x"' -Description 'old'
            $res2 = Install-GvhFromSource -SourceRoot $src -TargetDir $target2 -DesktopShortcut $true -StartMenu $true -BackgroundChecks $true -AutoStart $true -DataDir $dataDir2 -DesktopDir $desktopDir2 -ProgramsDir $programsDir2 -StartupDir $startupDir2 -SimulateShortcutFailure
            Assert-True (-not $res2.Success) 'the injected shortcut failure must fail the install'
            Assert-True $res2.RollbackSuccess ('rollback failed: ' + ($res2.RollbackFailed -join '; '))
            Assert-True (Test-Path -LiteralPath $paths2.DesktopShortcut) 'the pre-existing desktop shortcut must be restored'
            # Existence alone is not proof of restoration: the failed run created
            # the same path with different arguments. Assert the restored file
            # carries the pre-existing shortcut's arguments.
            $shell = New-Object -ComObject WScript.Shell
            $restored = $null
            try {
                $restored = $shell.CreateShortcut($paths2.DesktopShortcut)
                Assert-Equal '//B //Nologo "x"' $restored.Arguments 'the restored shortcut must carry the pre-existing arguments'
            } finally {
                if ($null -ne $restored) { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($restored) }
                [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
            }
        } finally {
            Remove-GvhTree $src
            Remove-GvhTree $base
            Remove-GvhTree $base2
        }
    }

    It 'writes a fresh config over a corrupt config file' {
        # The wizard promises a new config file when the on-disk one is corrupt,
        # even when the wizard values match the defaults.
        $src = New-GvhFakeSourceRoot
        $base = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-rb7-' + [guid]::NewGuid().ToString('N'))
        try {
            $target = Join-Path $base 'install'
            $dataDir = Join-Path $base 'data'
            $desktopDir = Join-Path $base 'desktop'
            $programsDir = Join-Path $base 'programs'
            $startupDir = Join-Path $base 'startup'
            foreach ($d in @($dataDir, $desktopDir, $programsDir, $startupDir)) {
                New-Item -ItemType Directory -Force -Path $d | Out-Null
            }
            Set-Content -LiteralPath (Join-Path $dataDir 'config.json') -Value '{ not json' -Encoding ASCII
            # Background checks off so this unit test never registers the real task.
            $res = Install-GvhFromSource -SourceRoot $src -TargetDir $target -DesktopShortcut $false -StartMenu $false -BackgroundChecks $false -AutoStart $false -DataDir $dataDir -DesktopDir $desktopDir -ProgramsDir $programsDir -StartupDir $startupDir
            Assert-True $res.Success ('Error: ' + $res.Error)
            Assert-True $res.ConfigWritten 'a corrupt config must be replaced with a valid file'
            $parsed = Get-Content -LiteralPath (Join-Path $dataDir 'config.json') -Raw | ConvertFrom-Json
            Assert-Equal 85 $parsed.warnUsedPercent
            Assert-Equal 92 $parsed.criticalUsedPercent
        } finally {
            Remove-GvhTree $src
            Remove-GvhTree $base
        }
    }
}

Describe 'Wizard event handler guard' {
    # The wizard runs under Set-StrictMode. PowerShell .NET event script blocks
    # attached with Add_Click receive $this (the raising control) and $args, but
    # NOT $sender; reading $sender under StrictMode is a hard error that would
    # crash every info-link click. Guard the source text so this cannot regress.
    $wizardPath = Join-Path $PSScriptRoot '..\installer\Install-GpuVramHealth.ps1'

    It 'does not read the unset $sender automatic variable' {
        $codeLines = Get-Content -LiteralPath $wizardPath | Where-Object { -not $_.TrimStart().StartsWith('#') }
        Assert-False (($codeLines -join "`n").Contains('$sender')) 'wizard code must not read the unset $sender automatic variable'
    }

    It 'reads per-row link data from $this.Tag' {
        $text = Get-Content -LiteralPath $wizardPath -Raw
        Assert-True ($text.Contains('$this.Tag')) 'wizard must read per-row link data from $this.Tag'
    }
}

Describe 'Uninstall Engine' {
    # Builds a throwaway installed tree: install folder with sentinels, data folder
    # with config/state/logs and a trusted manifest, fake shortcut folders with real
    # .lnk files, and a dummy self script inside the install folder (the staging
    # copy must handle the uninstaller living inside the folder being deleted).
    function New-GvhFakeInstall {
        $base = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-uni-' + [guid]::NewGuid().ToString('N'))
        $installDir = Join-Path $base 'install'
        $dataDir = Join-Path $base 'data'
        $desktopDir = Join-Path $base 'desktop'
        $programsDir = Join-Path $base 'programs'
        $startupDir = Join-Path $base 'startup'
        foreach ($d in @($installDir, $dataDir, $desktopDir, $programsDir, $startupDir)) {
            New-Item -ItemType Directory -Force -Path $d | Out-Null
        }
        New-Item -ItemType Directory -Force -Path (Join-Path $installDir 'src') | Out-Null
        New-Item -ItemType Directory -Force -Path (Join-Path $installDir 'installer') | Out-Null
        Set-Content -LiteralPath (Join-Path $installDir 'GpuVramHealth.ps1') -Value '# fake' -Encoding ASCII
        Set-Content -LiteralPath (Join-Path $installDir 'Watch-GpuVram.ps1') -Value '# fake' -Encoding ASCII
        Set-Content -LiteralPath (Join-Path $installDir 'src\Core.ps1') -Value '# fake' -Encoding ASCII
        $selfPath = Join-Path $installDir 'installer\Uninstall-GpuVramHealth.ps1'
        Set-Content -LiteralPath $selfPath -Value '# fake self' -Encoding ASCII
        Set-Content -LiteralPath (Join-Path $dataDir 'config.json') -Value '{}' -Encoding ASCII
        Set-Content -LiteralPath (Join-Path $dataDir 'watchdog-state.json') -Value '{}' -Encoding ASCII
        New-Item -ItemType Directory -Force -Path (Join-Path $dataDir 'logs') | Out-Null
        Set-Content -LiteralPath (Join-Path $dataDir 'logs\watch.log') -Value 'x' -Encoding ASCII
        $manifestPath = Get-GvhManifestPath -DataDir $dataDir
        $manifest = New-GvhInstallManifest -InstallDir $installDir -DesktopShortcut $true -StartMenu $true -WatchdogEnabled $true -WatchdogIntervalMinutes 5 -AutoStart $false -Version '1.0.0'
        Write-GvhInstallManifest -Manifest $manifest -ManifestPath $manifestPath
        $wscript = Get-GvhWScriptPath
        $paths = Get-GvhShortcutPaths -InstallDir $installDir -DesktopDir $desktopDir -ProgramsDir $programsDir -StartupDir $startupDir
        New-GvhShortcutFile -Path $paths.DesktopShortcut -TargetPath $wscript -Arguments '//B //Nologo "x"' -Description 'd'
        New-GvhShortcutFile -Path $paths.StartMenuAppShortcut -TargetPath $wscript -Description 'd'
        New-GvhShortcutFile -Path $paths.StartMenuUninstallShortcut -TargetPath $wscript -Description 'd'
        New-GvhShortcutFile -Path $paths.AutoStartShortcut -TargetPath $wscript -Description 'd'
        return [PSCustomObject]@{
            Base = $base; InstallDir = $installDir; DataDir = $dataDir
            DesktopDir = $desktopDir; ProgramsDir = $programsDir; StartupDir = $startupDir
            ManifestPath = $manifestPath; SelfPath = $selfPath; Paths = $paths
        }
    }

    function Invoke-GvhFakeUninstall {
        param([object]$Fake, [bool]$DeleteSettings = $false)
        # Uses a throwaway task name so tests never touch the real watchdog task.
        return Invoke-GvhUninstallRun -InstallDir $Fake.InstallDir -ManifestPath $Fake.ManifestPath -DataDir $Fake.DataDir -SelfPath $Fake.SelfPath -TaskName 'GvhUnitTest-NoSuchTask' -DesktopDir $Fake.DesktopDir -ProgramsDir $Fake.ProgramsDir -StartupDir $Fake.StartupDir -DeleteSettings $DeleteSettings
    }

    It 'builds six separate dialog list lines' {
        # The comma operator binds tighter than +; the core function parenthesizes the
        # concatenation so the dialog list never collapses into one string.
        $lines = @(Get-GvhUninstallRemovedLines -InstallDir 'C:\some\install')
        Assert-Equal 6 $lines.Count
        Assert-Equal 'Install folder: C:\some\install' $lines[0]
        Assert-Equal 'Install record (install.json)' $lines[5]
        foreach ($line in $lines) {
            Assert-True (-not [string]::IsNullOrWhiteSpace([string]$line)) 'every list line must be non-empty'
        }
    }

    It 'removes folder, shortcuts, and manifest but keeps settings by default' {
        $f = New-GvhFakeInstall
        try {
            $result = Invoke-GvhFakeUninstall -Fake $f
            Assert-True $result.Success ('uninstall should succeed; failed: ' + ($result.Failed -join '; '))
            Assert-False (Test-Path -LiteralPath $f.InstallDir) 'install folder should be gone'
            Assert-False (Test-Path -LiteralPath $f.ManifestPath) 'install record should be gone'
            Assert-False (Test-Path -LiteralPath $f.Paths.DesktopShortcut) 'desktop shortcut should be gone'
            Assert-False (Test-Path -LiteralPath $f.Paths.StartMenuAppShortcut) 'start menu app shortcut should be gone'
            Assert-False (Test-Path -LiteralPath $f.Paths.StartMenuUninstallShortcut) 'start menu uninstall shortcut should be gone'
            Assert-False (Test-Path -LiteralPath $f.Paths.AutoStartShortcut) 'auto-start shortcut should be gone'
            Assert-False (Test-Path -LiteralPath $f.Paths.StartMenuDir) 'empty start menu folder should be gone'
            Assert-True (Test-Path -LiteralPath (Join-Path $f.DataDir 'config.json')) 'config should be kept by default'
            Assert-True (Test-Path -LiteralPath (Join-Path $f.DataDir 'watchdog-state.json')) 'state should be kept by default'
            Assert-True (Test-Path -LiteralPath (Join-Path $f.DataDir 'logs')) 'logs should be kept by default'
        } finally {
            Remove-GvhTree $f.Base
        }
    }

    It 'deletes settings and logs only when asked' {
        $f = New-GvhFakeInstall
        try {
            $result = Invoke-GvhFakeUninstall -Fake $f -DeleteSettings $true
            Assert-True $result.Success ('uninstall should succeed; failed: ' + ($result.Failed -join '; '))
            Assert-False (Test-Path -LiteralPath $f.InstallDir) 'install folder should be gone'
            Assert-False (Test-Path -LiteralPath (Join-Path $f.DataDir 'config.json')) 'config should be deleted when asked'
            Assert-False (Test-Path -LiteralPath (Join-Path $f.DataDir 'watchdog-state.json')) 'state should be deleted when asked'
            Assert-False (Test-Path -LiteralPath (Join-Path $f.DataDir 'logs')) 'logs should be deleted when asked'
        } finally {
            Remove-GvhTree $f.Base
        }
    }

    It 'aborts before deleting the folder while the monitor GUI is running' {
        $f = New-GvhFakeInstall
        $mutex = $null
        try {
            # Holding the single-instance mutex makes the engine see the GUI as running.
            $mutex = New-Object System.Threading.Mutex($false, 'Local\GpuVramHealthMonitor-Panel')
            $result = Invoke-GvhFakeUninstall -Fake $f
            Assert-True $result.GuiRunning 'engine should report the GUI as running'
            Assert-False $result.Success 'engine should not report success on abort'
            Assert-True (Test-Path -LiteralPath $f.InstallDir) 'install folder must survive the abort'
            Assert-True (Test-Path -LiteralPath $f.ManifestPath) 'install record must survive the abort'
            Assert-False (Test-Path -LiteralPath $f.Paths.DesktopShortcut) 'shortcuts are removed before the abort check'
        } finally {
            if ($null -ne $mutex) { $mutex.Dispose() }
            Remove-GvhTree $f.Base
        }
    }

    It 'refuses to delete a folder that contains the data directory' {
        # Defense in depth: even a trusted-looking manifest must not hand a
        # dangerous ancestor directory to the recursive delete.
        $base = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-uni2-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Force -Path $base | Out-Null
        $dataDir = Join-Path $base 'data'
        New-Item -ItemType Directory -Force -Path $dataDir | Out-Null
        $keep = Join-Path $base 'keep.txt'
        Set-Content -LiteralPath $keep -Value 'user content' -Encoding ASCII
        try {
            $res = Invoke-GvhUninstallRun -InstallDir $base -ManifestPath (Join-Path $dataDir 'install.json') -DataDir $dataDir -SelfPath (Join-Path $base 'self.ps1') -TaskName 'GvhUnitTest-NoSuchTask'
            Assert-False $res.Success 'the engine must refuse an ancestor install folder'
            Assert-True (($res.Failed -join '; ') -match 'contains the monitor data directory') ('failed list: ' + ($res.Failed -join '; '))
            Assert-True (Test-Path -LiteralPath $keep) 'ancestor folder and its content must survive'
        } finally {
            Remove-GvhTree $base
        }
    }
}

Describe 'Engine output isolation' {
    # Install-GvhFromSource must return exactly one result object even when the
    # OnStep progress callback writes to the pipeline. A leaking callback would
    # turn the return value into an array and break $result.Success access under
    # StrictMode. The preflight target check fails fast on a drive root, so this
    # test never mutates anything.
    It 'returns a single result object when OnStep writes pipeline output' {
        $steps = New-Object System.Collections.Generic.List[string]
        $repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
        $driveRoot = [System.IO.Path]::GetPathRoot($repoRoot)
        $res = Install-GvhFromSource -SourceRoot $repoRoot -TargetDir $driveRoot -OnStep {
            param($m)
            $steps.Add([string]$m)
            Write-Output ('leak:' + $m)
        }
        Assert-True ($res -is [pscustomobject]) 'the engine must return one result object, not pipeline output'
        Assert-False $res.Success 'a drive-root target must fail preflight'
        Assert-True ($steps.Count -ge 1) 'the progress callback must still run'
    }
}