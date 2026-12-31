# InstallerCore.ps1 - GUI-free, dot-sourceable installer helpers for GPU-VRAM Health Monitor.
#
# This library holds every piece of installer logic that does not require WinForms:
# preflight checks, install-target validation, the payload allowlist, install-manifest
# read/write/validation, settings validation and dirty detection, shortcut path/target
# generation, watchdog scheduled-task construction, auto-start shortcuts, and the
# rollback journal. Pure functions come first so unit tests can cover them without a GUI.
#
# The wizard (Install-GpuVramHealth.ps1) and the uninstaller dot-source this file.
# Compatible with Windows PowerShell 5.1 and PowerShell 7+. Pure ASCII.

# Dot-source the shared core once. The guard keeps repeated dot-sourcing harmless and
# lets Run-Tests.ps1 (which already loaded Core.ps1) reuse the same definitions.
if (-not (Get-Command -Name 'Get-GvhDefaultConfig' -ErrorAction SilentlyContinue)) {
    . (Join-Path $PSScriptRoot '..\src\Core.ps1')
}

$script:GvhInstallerVersion = '1.0.0'
$script:GvhManifestSchemaVersion = 1
$script:GvhInstallManifestName = 'install.json'

# ---------------------------------------------------------------------------
# Path helpers
# ---------------------------------------------------------------------------

function Get-GvhNormalizedPath {
    param([string]$Path)
    # Returns an absolute, case-preserving path that always ends with a single
    # directory separator, or $null when the input is blank or unparseable.
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    try {
        $full = [System.IO.Path]::GetFullPath($Path)
    } catch {
        return $null
    }
    if (-not $full.EndsWith('\')) { $full = $full + '\' }
    return $full
}

function Test-GvhPathIsUnder {
    param([string]$Child, [string]$Ancestor)
    # True when $Child lives strictly inside $Ancestor (equal does not count).
    $c = Get-GvhNormalizedPath $Child
    $a = Get-GvhNormalizedPath $Ancestor
    if ($null -eq $c -or $null -eq $a) { return $false }
    if ($c -eq $a) { return $false }
    return $c.StartsWith($a, [System.StringComparison]::OrdinalIgnoreCase)
}

function Test-GvhPathsConflict {
    param([string]$PathA, [string]$PathB)
    # True when the two paths are equal or one contains the other.
    $a = Get-GvhNormalizedPath $PathA
    $b = Get-GvhNormalizedPath $PathB
    if ($null -eq $a -or $null -eq $b) { return $false }
    if ($a -eq $b) { return $true }
    if ($a.StartsWith($b, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    if ($b.StartsWith($a, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    return $false
}

function Test-GvhIsDriveRoot {
    param([string]$Path)
    $norm = Get-GvhNormalizedPath $Path
    if ($null -eq $norm) { return $false }
    # Drive roots normalize to something like 'C:\'.
    return ($norm -match '^[A-Za-z]:\\$')
}

# ---------------------------------------------------------------------------
# Preflight checks
# ---------------------------------------------------------------------------

function Test-GvhOsSupported {
    param([int]$Build = -1)
    # Windows 10 (build 10240+) and Windows 11 (22000+) are supported. Older builds
    # (Windows 7/8/8.1) are not. The build number is injectable for unit tests.
    if ($Build -lt 0) { $Build = [System.Environment]::OSVersion.Version.Build }
    return ($Build -ge 10240)
}

function Get-GvhWindowsPowerShellPath {
    param([string]$SystemRoot = $env:SystemRoot)
    return (Join-Path $SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
}

function Test-GvhPowerShell51Present {
    param([string]$SystemRoot = $env:SystemRoot)
    return (Test-Path -LiteralPath (Get-GvhWindowsPowerShellPath $SystemRoot))
}

function Test-GvhTargetWritable {
    param([string]$TargetPath)
    # Probes write access without leaving anything behind. If the target exists as a
    # directory, a temp file is created and removed inside it. If it does not exist,
    # the nearest existing ancestor is probed (the installer creates the directory).
    # Returns $true when the target (or its closest existing ancestor) is writable.
    $norm = Get-GvhNormalizedPath $TargetPath
    if ($null -eq $norm) { return $false }
    $norm = $norm.TrimEnd('\')
    if (Test-Path -LiteralPath $norm -PathType Container) {
        $probe = Join-Path $norm ('.gvh-write-probe-' + [guid]::NewGuid().ToString('N'))
        try {
            $fs = [System.IO.File]::Open($probe, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
            $fs.Close()
            $fs.Dispose()
            Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
            return $true
        } catch {
            return $false
        }
    }
    # Walk up to the nearest existing ancestor and probe that.
    $parent = Split-Path -Path $norm -Parent
    while (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent)) {
        $parent = Split-Path -Path $parent -Parent
    }
    if ([string]::IsNullOrWhiteSpace($parent)) { return $false }
    $probe = Join-Path $parent ('.gvh-write-probe-' + [guid]::NewGuid().ToString('N'))
    try {
        $fs = [System.IO.File]::Open($probe, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        $fs.Close()
        $fs.Dispose()
        Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
        return $true
    } catch {
        return $false
    }
}

# ---------------------------------------------------------------------------
# Install-target validation
# ---------------------------------------------------------------------------

function Get-GvhSystemFolderPaths {
    param([string]$SystemRoot = $env:SystemRoot)
    $folders = @()
    if (-not [string]::IsNullOrWhiteSpace($SystemRoot)) { $folders += $SystemRoot }
    if (-not [string]::IsNullOrWhiteSpace($env:ProgramFiles)) { $folders += $env:ProgramFiles }
    if (-not [string]::IsNullOrWhiteSpace(${env:ProgramFiles(x86)})) { $folders += ${env:ProgramFiles(x86)} }
    if (-not [string]::IsNullOrWhiteSpace($env:CommonProgramFiles)) { $folders += $env:CommonProgramFiles }
    return $folders
}

function Test-GvhInstallTargetValid {
    param(
        [Parameter(Mandatory = $true)][string]$TargetPath,
        [Parameter(Mandatory = $true)][string]$SourceRoot,
        [string]$DataDir = (Get-GvhDefaultDataDir),
        [string]$SystemRoot = $env:SystemRoot,
        [switch]$SkipSourceConflict
    )
    # Returns $null when the target is acceptable, otherwise a plain-language reason.
    $norm = Get-GvhNormalizedPath $TargetPath
    if ($null -eq $norm) {
        return 'The selected folder path could not be resolved. Please choose a different folder.'
    }
    $normTrimmed = $norm.TrimEnd('\')
    if (Test-GvhIsDriveRoot $norm) {
        return 'The selected folder is a drive root. Please choose a normal folder instead.'
    }
    foreach ($sys in @(Get-GvhSystemFolderPaths $SystemRoot)) {
        $sysNorm = Get-GvhNormalizedPath $sys
        if ($null -eq $sysNorm) { continue }
        if ($normTrimmed -eq $sysNorm.TrimEnd('\')) {
            return 'The selected folder is a Windows system folder. Please choose a different folder.'
        }
        if (Test-GvhPathIsUnder $normTrimmed $sys) {
            return 'The selected folder is inside a Windows system folder. Please choose a different folder.'
        }
        # An ancestor of a system folder would make uninstall recursive deletes
        # dangerous, so reject that direction too.
        if (Test-GvhPathIsUnder $sysNorm.TrimEnd('\') $normTrimmed) {
            return 'The selected folder contains a Windows system folder. Please choose a different folder.'
        }
    }
    $dataNorm = Get-GvhNormalizedPath $DataDir
    if ($null -ne $dataNorm) {
        if ($normTrimmed -eq $dataNorm.TrimEnd('\') -or (Test-GvhPathIsUnder $normTrimmed $DataDir)) {
            return 'The selected folder is inside the monitor data directory. Please choose a different folder.'
        }
        # The target must not CONTAIN the data directory either: uninstall deletes
        # the recorded install folder recursively, so an ancestor of the data
        # directory (for example the user profile or %LOCALAPPDATA%) would take
        # settings and logs with it.
        if (Test-GvhPathIsUnder $dataNorm.TrimEnd('\') $normTrimmed) {
            return 'The selected folder contains the monitor data directory. Please choose a different folder.'
        }
    }
    if (-not $SkipSourceConflict -and (Test-GvhPathsConflict $normTrimmed $SourceRoot)) {
        return 'The selected folder overlaps the installer source folder. Please choose a different folder.'
    }
    if (-not (Test-GvhTargetWritable $normTrimmed)) {
        return 'The selected folder is not writable. Please choose a different folder or adjust its permissions.'
    }
    return $null
}

function Test-GvhBuildOutputDirAllowed {
    param(
        [Parameter(Mandatory = $true)][string]$OutputDir,
        [Parameter(Mandatory = $true)][string]$RepoRoot
    )
    # Returns $null when the build output folder is acceptable, otherwise a plain
    # reason. The build script deletes this folder recursively before packing, so it
    # must never be a drive root, a system folder, or at or above the repository root.
    $norm = Get-GvhNormalizedPath $OutputDir
    if ($null -eq $norm) {
        return 'The build output folder path could not be resolved. Please choose a different folder.'
    }
    $normTrimmed = $norm.TrimEnd('\')
    if (Test-GvhIsDriveRoot $norm) {
        return 'The build output folder is a drive root. Please choose a different folder.'
    }
    foreach ($sys in @(Get-GvhSystemFolderPaths)) {
        $sysNorm = Get-GvhNormalizedPath $sys
        if ($null -eq $sysNorm) { continue }
        if ($normTrimmed -eq $sysNorm.TrimEnd('\') -or (Test-GvhPathIsUnder $normTrimmed $sys)) {
            return 'The build output folder is inside a system folder. Please choose a different folder.'
        }
        if (Test-GvhPathIsUnder $sysNorm.TrimEnd('\') $normTrimmed) {
            return 'The build output folder contains a system folder. Please choose a different folder.'
        }
    }
    # Check for null before calling TrimEnd, otherwise the defensive branch
    # below is unreachable and an unresolvable repository root would throw.
    $repoRaw = Get-GvhNormalizedPath $RepoRoot
    if ($null -eq $repoRaw) {
        return 'The repository root could not be resolved.'
    }
    $repoNorm = $repoRaw.TrimEnd('\')
    if ($normTrimmed -eq $repoNorm) {
        return 'The build output folder is the repository root. Please choose a different folder.'
    }
    if (Test-GvhPathIsUnder $repoNorm $normTrimmed) {
        return 'The build output folder contains the repository root. Please choose a different folder.'
    }
    return $null
}

# ---------------------------------------------------------------------------
# Payload allowlist
# ---------------------------------------------------------------------------

function Get-GvhPayloadAllowlist {
    # Relative paths (backslash-separated) copied into the install folder / ZIP.
    return @(
        'GpuVramHealth.ps1',
        'Watch-GpuVram.ps1',
        'src\Core.ps1',
        'src\SettingsDialog.ps1',
        'Run-GpuVramHealthHidden.vbs',
        'Run-WatchGpuVramHidden.vbs',
        'installer\InstallerCore.ps1',
        'installer\Install-GpuVramHealth.ps1',
        'installer\Uninstall-GpuVramHealth.ps1',
        'installer\Install-GpuVramHealthHidden.vbs',
        'installer\Uninstall-GpuVramHealthHidden.vbs',
        'README.md',
        'LICENSE'
    )
}

function Get-GvhPayloadExclusions {
    # Runtime-root .ps1/.vbs files that are intentionally never shipped.
    return @('Setup-GpuVramHealth.ps1')
}

function Get-GvhRuntimeRootFiles {
    param([Parameter(Mandatory = $true)][string]$SourceRoot)
    # Enumerates *.ps1 and *.vbs under the runtime roots: the source root itself,
    # src\, and installer\. Returns relative paths with forward slashes.
    $norm = Get-GvhNormalizedPath $SourceRoot
    if ($null -eq $norm) { return @() }
    $norm = $norm.TrimEnd('\')
    $results = New-Object System.Collections.Generic.List[string]
    $roots = @('.', 'src', 'installer')
    foreach ($rel in $roots) {
        $dir = if ($rel -eq '.') { $norm } else { Join-Path $norm $rel }
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
        $found = @(Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -eq '.ps1' -or $_.Extension -eq '.vbs' })
        foreach ($f in $found) {
            $relPath = $f.FullName.Substring($norm.Length).TrimStart('\')
            $relPath = $relPath -replace '\\', '/'
            $results.Add($relPath)
        }
    }
    return @($results | Sort-Object -Unique)
}

function Test-GvhRuntimeFilesAllowed {
    param([Parameter(Mandatory = $true)][string]$SourceRoot)
    # Returns the relative paths (forward slash) of runtime .ps1/.vbs files that are
    # neither in the allowlist nor a known exclusion. Empty array means all clear.
    $allow = @(Get-GvhPayloadAllowlist | ForEach-Object { $_ -replace '\\', '/' })
    $exclude = @(Get-GvhPayloadExclusions | ForEach-Object { $_ -replace '\\', '/' })
    $scanned = @(Get-GvhRuntimeRootFiles $SourceRoot)
    $unexpected = New-Object System.Collections.Generic.List[string]
    foreach ($f in $scanned) {
        if ($allow -contains $f) { continue }
        if ($exclude -contains $f) { continue }
        $unexpected.Add($f)
    }
    return @($unexpected | Sort-Object)
}

function Get-GvhMissingPayloadFiles {
    param([Parameter(Mandatory = $true)][string]$SourceRoot)
    # Returns the allowlist entries (backslash relative) that are not present on disk.
    $norm = Get-GvhNormalizedPath $SourceRoot
    if ($null -eq $norm) { return @(Get-GvhPayloadAllowlist) }
    $norm = $norm.TrimEnd('\')
    $missing = New-Object System.Collections.Generic.List[string]
    foreach ($rel in @(Get-GvhPayloadAllowlist)) {
        $full = Join-Path $norm $rel
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
            $missing.Add($rel)
        }
    }
    return @($missing)
}

# ---------------------------------------------------------------------------
# Install manifest
# ---------------------------------------------------------------------------

function Get-GvhManifestPath {
    param([string]$DataDir = (Get-GvhDefaultDataDir))
    return (Join-Path $DataDir $script:GvhInstallManifestName)
}

function New-GvhInstallManifest {
    param(
        [Parameter(Mandatory = $true)][string]$InstallDir,
        [bool]$DesktopShortcut = $true,
        [bool]$StartMenu = $true,
        [bool]$WatchdogEnabled = $true,
        [int]$WatchdogIntervalMinutes = 5,
        [bool]$AutoStart = $false,
        [string]$Version = $script:GvhInstallerVersion
    )
    $components = [ordered]@{
        desktopShortcut           = [bool]$DesktopShortcut
        startMenu                 = [bool]$StartMenu
        watchdogEnabled           = [bool]$WatchdogEnabled
        watchdogIntervalMinutes   = [int]$WatchdogIntervalMinutes
        autoStart                 = [bool]$AutoStart
    }
    return [PSCustomObject][ordered]@{
        schemaVersion = $script:GvhManifestSchemaVersion
        version       = [string]$Version
        installDir    = [string]$InstallDir
        components    = [PSCustomObject]$components
        installedAt   = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    }
}

function Write-GvhInstallManifest {
    param(
        [Parameter(Mandatory = $true)]$Manifest,
        [Parameter(Mandatory = $true)][string]$ManifestPath
    )
    $parent = Split-Path -Parent $ManifestPath
    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    $json = $Manifest | ConvertTo-Json -Depth 6
    $tmp = $ManifestPath + '.tmp'
    [System.IO.File]::WriteAllText($tmp, $json, $script:GvhUtf8NoBom)
    Move-Item -LiteralPath $tmp -Destination $ManifestPath -Force
}

function Read-GvhInstallManifest {
    param([Parameter(Mandatory = $true)][string]$ManifestPath)
    # Strict parse. Returns the manifest object, or $null when missing or unparseable.
    if (-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)) { return $null }
    try {
        $raw = [System.IO.File]::ReadAllText($ManifestPath, [System.Text.Encoding]::UTF8).TrimStart([char]0xFEFF)
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        return ($raw | ConvertFrom-Json)
    } catch {
        return $null
    }
}

function Test-GvhManifestTrusted {
    param(
        $Manifest,
        [Parameter(Mandatory = $true)][string]$SourceRoot,
        [string]$DataDir = (Get-GvhDefaultDataDir),
        [string]$SystemRoot = $env:SystemRoot,
        [switch]$SkipSourceConflict
    )
    # Validates a parsed manifest against the trust rules. Returns a PSCustomObject:
    #   Trusted (bool), Reason (string, empty when trusted), InstallDir (normalized).
    # -SkipSourceConflict disables only the installer-source overlap rule; the
    # uninstaller uses it because its own script lives inside the recorded folder.
    $result = [PSCustomObject]@{ Trusted = $false; Reason = ''; InstallDir = $null }
    if ($null -eq $Manifest) {
        $result.Reason = 'No install manifest was found, so this looks like a fresh install.'
        return $result
    }
    $schema = Get-GvhJsonProp $Manifest 'schemaVersion'
    # TryParse, never a direct cast: a non-numeric schemaVersion must reject the
    # manifest gracefully instead of throwing under a Stop error preference.
    $schemaNum = 0
    if ($null -eq $schema -or -not [int]::TryParse([string]$schema, [ref]$schemaNum) -or $schemaNum -ne $script:GvhManifestSchemaVersion) {
        $result.Reason = 'The install manifest uses an unknown format and was ignored.'
        return $result
    }
    $installDir = Get-GvhJsonProp $Manifest 'installDir'
    if ([string]::IsNullOrWhiteSpace([string]$installDir)) {
        $result.Reason = 'The install manifest does not record a valid install folder.'
        return $result
    }
    $norm = Get-GvhNormalizedPath ([string]$installDir)
    if ($null -eq $norm) {
        $result.Reason = 'The install folder recorded in the manifest could not be resolved.'
        return $result
    }
    $result.InstallDir = $norm.TrimEnd('\')
    $normTrimmed = $result.InstallDir
    if (Test-GvhIsDriveRoot $norm) {
        $result.Reason = 'The manifest install folder is a drive root and was ignored.'
        return $result
    }
    foreach ($sys in @(Get-GvhSystemFolderPaths $SystemRoot)) {
        $sysNorm = Get-GvhNormalizedPath $sys
        if ($null -eq $sysNorm) { continue }
        if ($normTrimmed -eq $sysNorm.TrimEnd('\') -or (Test-GvhPathIsUnder $normTrimmed $sys)) {
            $result.Reason = 'The manifest install folder is a system folder and was ignored.'
            return $result
        }
        if (Test-GvhPathIsUnder $sysNorm.TrimEnd('\') $normTrimmed) {
            $result.Reason = 'The manifest install folder contains a system folder and was ignored.'
            return $result
        }
    }
    $dataNorm = Get-GvhNormalizedPath $DataDir
    if ($null -ne $dataNorm) {
        if ($normTrimmed -eq $dataNorm.TrimEnd('\') -or (Test-GvhPathIsUnder $normTrimmed $DataDir)) {
            $result.Reason = 'The manifest install folder is inside the data directory and was ignored.'
            return $result
        }
        # Same rule as install-target validation, both directions: uninstall
        # deletes the recorded folder recursively, so a manifest pointing at an
        # ancestor of the data directory must never be trusted.
        if (Test-GvhPathIsUnder $dataNorm.TrimEnd('\') $normTrimmed) {
            $result.Reason = 'The manifest install folder contains the monitor data directory and was ignored.'
            return $result
        }
    }
    if (-not $SkipSourceConflict) {
        if (Test-GvhPathsConflict $normTrimmed $SourceRoot) {
            $result.Reason = 'The manifest install folder overlaps the installer source folder and was ignored.'
            return $result
        }
    }
    if (-not (Test-Path -LiteralPath (Join-Path $normTrimmed 'GpuVramHealth.ps1') -PathType Leaf)) {
        $result.Reason = 'The manifest install folder is missing the monitor files and was ignored.'
        return $result
    }
    if (-not (Test-Path -LiteralPath (Join-Path $normTrimmed 'src\Core.ps1') -PathType Leaf)) {
        $result.Reason = 'The manifest install folder is missing core files and was ignored.'
        return $result
    }
    $result.Trusted = $true
    return $result
}

# ---------------------------------------------------------------------------
# Settings validation and dirty detection
# ---------------------------------------------------------------------------

function Get-GvhSettingsBaseline {
    param([string]$ConfigPath)
    # Parses the raw on-disk config separately from Read-GvhConfig's resolved view and
    # distinguishes three states: missing, corrupt, valid. The baseline values are the
    # raw on-disk numbers (defaults fill any missing key or a missing/corrupt file).
    $def = Get-GvhDefaultConfig
    if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
        $ConfigPath = Join-Path (Get-GvhDefaultDataDir) 'config.json'
    }
    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
        return [PSCustomObject]@{
            State = 'missing'
            Warn = [int]$def.warnUsedPercent
            Critical = [int]$def.criticalUsedPercent
            MinFree = [int]$def.minFreeMiBWarning
        }
    }
    try {
        $raw = [System.IO.File]::ReadAllText($ConfigPath, [System.Text.Encoding]::UTF8).TrimStart([char]0xFEFF)
        if ([string]::IsNullOrWhiteSpace($raw)) { throw 'empty' }
        $parsed = $raw | ConvertFrom-Json
        $warn = [int]$def.warnUsedPercent
        $crit = [int]$def.criticalUsedPercent
        $minFree = [int]$def.minFreeMiBWarning
        $v = Get-GvhJsonProp $parsed 'warnUsedPercent'
        if ($null -ne $v) { try { $warn = [int]$v } catch { } }
        $v = Get-GvhJsonProp $parsed 'criticalUsedPercent'
        if ($null -ne $v) { try { $crit = [int]$v } catch { } }
        $v = Get-GvhJsonProp $parsed 'minFreeMiBWarning'
        if ($null -ne $v) { try { $minFree = [int]$v } catch { } }
        return [PSCustomObject]@{
            State = 'valid'
            Warn = $warn
            Critical = $crit
            MinFree = $minFree
        }
    } catch {
        return [PSCustomObject]@{
            State = 'corrupt'
            Warn = [int]$def.warnUsedPercent
            Critical = [int]$def.criticalUsedPercent
            MinFree = [int]$def.minFreeMiBWarning
        }
    }
}

function Get-GvhWizardInitialSettings {
    param(
        [Parameter(Mandatory = $true)]$Baseline,
        [int]$Interval = 5
    )
    # Builds the wizard's prefilled settings from a baseline: clamps each field into its
    # control range, then migrates critical above warn when the raw file had critical <=
    # warn. Returns Warn, Critical, MinFree, Interval, and MigratedCritical.
    $warn = [int]$Baseline.Warn
    if ($warn -lt 10) { $warn = 10 }
    if ($warn -gt 99) { $warn = 99 }
    $crit = [int]$Baseline.Critical
    if ($crit -lt 11) { $crit = 11 }
    if ($crit -gt 100) { $crit = 100 }
    $minFree = [int]$Baseline.MinFree
    if ($minFree -lt 0) { $minFree = 0 }
    if ($minFree -gt 65536) { $minFree = 65536 }
    $migrated = $false
    if ($crit -le $warn) {
        $crit = $warn + 1
        if ($crit -gt 100) { $crit = 100 }
        $migrated = $true
    }
    $interval = [int]$Interval
    if ($interval -lt 1) { $interval = 1 }
    if ($interval -gt 60) { $interval = 60 }
    return [PSCustomObject]@{
        Warn = $warn
        Critical = $crit
        MinFree = $minFree
        Interval = $interval
        MigratedCritical = $migrated
    }
}

function Test-GvhSettingsDirty {
    param(
        [Parameter(Mandatory = $true)]$Baseline,
        [Parameter(Mandatory = $true)]$Wizard
    )
    # Compares the wizard's chosen config values against the raw on-disk baseline.
    # Returns WarnChanged, CriticalChanged, MinFreeChanged, and AnyConfigChanged.
    $warnChanged = ([int]$Wizard.Warn -ne [int]$Baseline.Warn)
    $critChanged = ([int]$Wizard.Critical -ne [int]$Baseline.Critical)
    $minFreeChanged = ([int]$Wizard.MinFree -ne [int]$Baseline.MinFree)
    return [PSCustomObject]@{
        WarnChanged = $warnChanged
        CriticalChanged = $critChanged
        MinFreeChanged = $minFreeChanged
        AnyConfigChanged = ($warnChanged -or $critChanged -or $minFreeChanged)
    }
}

function Test-GvhSettingsValid {
    param(
        [int]$Warn,
        [int]$Critical,
        [int]$MinFree,
        [int]$Interval
    )
    # Returns an array of plain-language problems. Empty array means the combination is
    # acceptable. The only cross-field rule is Critical > Warn.
    $problems = New-Object System.Collections.Generic.List[string]
    if ($Warn -lt 10 -or $Warn -gt 99) { $problems.Add('The warning level must be between 10 and 99 percent.') }
    if ($Critical -lt 11 -or $Critical -gt 100) { $problems.Add('The critical level must be between 11 and 100 percent.') }
    if ($MinFree -lt 0 -or $MinFree -gt 65536) { $problems.Add('The minimum free VRAM must be between 0 and 65536 MiB.') }
    if ($Interval -lt 1 -or $Interval -gt 60) { $problems.Add('The background check interval must be between 1 and 60 minutes.') }
    if ($Critical -le $Warn) { $problems.Add('The critical level must be higher than the warning level.') }
    return @($problems)
}

function ConvertFrom-GvhIsoDurationToMinutes {
    param([string]$IsoDuration)
    # Parses the ISO-8601 duration strings Task Scheduler returns (for example PT5M,
    # PT1H30M, P1D) into whole minutes. Returns $null when it cannot be parsed.
    if ([string]::IsNullOrWhiteSpace($IsoDuration)) { return $null }
    $text = $IsoDuration.Trim().ToUpperInvariant()
    if ($text -notmatch '^P') { return $null }
    $days = 0
    $hours = 0
    $minutes = 0
    $m = [regex]::Match($text, '^P(?:(\d+)D)?')
    if ($m.Success -and $m.Groups[1].Success) { $days = [int]$m.Groups[1].Value }
    $m = [regex]::Match($text, 'T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?$')
    if ($m.Success) {
        if ($m.Groups[1].Success) { $hours = [int]$m.Groups[1].Value }
        if ($m.Groups[2].Success) { $minutes = [int]$m.Groups[2].Value }
    }
    return ($days * 1440) + ($hours * 60) + $minutes
}

# ---------------------------------------------------------------------------
# Shortcut path/target generation
# ---------------------------------------------------------------------------

function Get-GvhWScriptPath {
    param([string]$SystemRoot = $env:SystemRoot)
    return (Join-Path $SystemRoot 'System32\wscript.exe')
}

function Get-GvhShortcutPaths {
    param(
        [Parameter(Mandatory = $true)][string]$InstallDir,
        [string]$DesktopDir = [Environment]::GetFolderPath('Desktop'),
        [string]$ProgramsDir = [Environment]::GetFolderPath('Programs'),
        [string]$StartupDir = [Environment]::GetFolderPath('Startup')
    )
    # Returns every shortcut path the installer can manage, plus the target launcher for
    # each. InstallDir is the installed app folder; launchers live inside it.
    $norm = Get-GvhNormalizedPath $InstallDir
    if ($null -eq $norm) { $norm = $InstallDir }
    $norm = $norm.TrimEnd('\')
    $guiLauncher = Join-Path $norm 'Run-GpuVramHealthHidden.vbs'
    $watchLauncher = Join-Path $norm 'Run-WatchGpuVramHidden.vbs'
    $uninstallLauncher = Join-Path (Join-Path $norm 'installer') 'Uninstall-GpuVramHealthHidden.vbs'
    $startMenuDir = Join-Path $ProgramsDir 'GPU-VRAM Health Monitor'
    return [PSCustomObject]@{
        InstallDir = $norm
        GuiLauncher = $guiLauncher
        WatchLauncher = $watchLauncher
        UninstallLauncher = $uninstallLauncher
        DesktopShortcut = Join-Path $DesktopDir 'GPU-VRAM Health Monitor.lnk'
        StartMenuDir = $startMenuDir
        StartMenuAppShortcut = Join-Path $startMenuDir 'GPU-VRAM Health Monitor.lnk'
        StartMenuUninstallShortcut = Join-Path $startMenuDir 'Uninstall GPU-VRAM Health Monitor.lnk'
        AutoStartShortcut = Join-Path $StartupDir 'GPU-VRAM Health Monitor.lnk'
    }
}

function New-GvhShortcutFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$TargetPath,
        [string]$Arguments = '',
        [string]$WorkingDirectory = '',
        [string]$Description = ''
    )
    # Creates a .lnk via the WScript.Shell COM object (the same approach the existing
    # Setup script uses). The parent folder is created when missing.
    $parent = Split-Path -Parent $Path
    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    $shell = New-Object -ComObject WScript.Shell
    $sc = $shell.CreateShortcut($Path)
    $sc.TargetPath = $TargetPath
    if (-not [string]::IsNullOrWhiteSpace($Arguments)) { $sc.Arguments = $Arguments }
    if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) { $sc.WorkingDirectory = $WorkingDirectory }
    if (-not [string]::IsNullOrWhiteSpace($Description)) { $sc.Description = $Description }
    $sc.Save()
    [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
}

function Remove-GvhShortcutFile {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (Test-Path -LiteralPath $Path) {
        Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
        return $true
    }
    return $false
}

# ---------------------------------------------------------------------------
# Watchdog scheduled task
# ---------------------------------------------------------------------------

function New-GvhWatchdogTaskComponents {
    param(
        [Parameter(Mandatory = $true)][string]$WatchLauncher,
        [int]$IntervalMinutes = 5,
        [string]$TaskName = $script:GvhDefaultTaskName
    )
    # Builds the scheduled-task pieces exactly as Setup-GpuVramHealth.ps1 did, but without
    # registering anything, so unit tests can assert the settings. Returns an object with
    # TaskName, Action, Trigger, Principal, Settings, Description, and IntervalMinutes.
    if ($IntervalMinutes -lt 1 -or $IntervalMinutes -gt 60) {
        throw ('IntervalMinutes must be between 1 and 60 (got ' + $IntervalMinutes + ')')
    }
    $wscriptExe = Get-GvhWScriptPath
    $argLine = '//B //Nologo "{0}"' -f $WatchLauncher
    $action = New-ScheduledTaskAction -Execute $wscriptExe -Argument $argLine
    $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).Date -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes) -RepetitionDuration (New-TimeSpan -Days 3650)
    $userId = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    $principal = New-ScheduledTaskPrincipal -UserId $userId -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries `
        -StartWhenAvailable `
        -MultipleInstances IgnoreNew `
        -Priority 4 `
        -ExecutionTimeLimit (New-TimeSpan -Minutes 2)
    $desc = ('Checks GPU VRAM usage every {0}m and alerts before VRAM exhaustion (alert-only by default).' -f $IntervalMinutes)
    return [PSCustomObject]@{
        TaskName = $TaskName
        Action = $action
        Trigger = $trigger
        Principal = $principal
        Settings = $settings
        Description = $desc
        IntervalMinutes = $IntervalMinutes
    }
}

function Install-GvhWatchdogTask {
    param(
        [Parameter(Mandatory = $true)][string]$WatchLauncher,
        [int]$IntervalMinutes = 5,
        [string]$TaskName = $script:GvhDefaultTaskName,
        [switch]$SimulateTaskFailure
    )
    # Registers the watchdog task. $SimulateTaskFailure is a test-only seam that throws
    # right before registration so rollback can be proven without a real failure.
    if (-not (Test-Path -LiteralPath $WatchLauncher -PathType Leaf)) {
        throw ('Watchdog launcher not found: ' + $WatchLauncher)
    }
    $components = New-GvhWatchdogTaskComponents -WatchLauncher $WatchLauncher -IntervalMinutes $IntervalMinutes -TaskName $TaskName
    if ($SimulateTaskFailure) {
        throw 'Simulated scheduled-task registration failure (test injection).'
    }
    Register-ScheduledTask `
        -TaskName $components.TaskName `
        -Action $components.Action `
        -Trigger $components.Trigger `
        -Principal $components.Principal `
        -Settings $components.Settings `
        -Description $components.Description `
        -Force | Out-Null
    $verified = Get-ScheduledTask -TaskName $TaskName
    $info = Get-ScheduledTaskInfo -TaskName $TaskName
    return [PSCustomObject]@{
        TaskName = $TaskName
        State = [string]$verified.State
        IntervalMinutes = $IntervalMinutes
        NextRun = $info.NextRunTime
        User = $components.Principal.UserId
    }
}

function Uninstall-GvhWatchdogTask {
    param([string]$TaskName = $script:GvhDefaultTaskName)
    $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($null -ne $existing) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        return $true
    }
    return $false
}

function Get-GvhWatchdogTaskIntervalMinutes {
    param([string]$TaskName = $script:GvhDefaultTaskName)
    # Reads the registered task's repetition interval in minutes. Returns $null when the
    # task is missing or its interval cannot be parsed. A registered task exposes its
    # triggers via the plural .Triggers property; the exported XML is a fallback.
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($null -eq $task) { return $null }
    $intervalText = ''
    try {
        $triggers = @($task.Triggers)
        if ($triggers.Count -gt 0 -and $null -ne $triggers[0]) {
            $intervalText = [string]$triggers[0].Repetition.Interval
        }
    } catch {
        $intervalText = ''
    }
    if ([string]::IsNullOrWhiteSpace($intervalText)) {
        try {
            $xml = Export-ScheduledTask -TaskName $TaskName
            if ($xml -match '<Interval>([^<]+)</Interval>') { $intervalText = $Matches[1] }
        } catch { }
    }
    if ([string]::IsNullOrWhiteSpace($intervalText)) { return $null }
    return (ConvertFrom-GvhIsoDurationToMinutes $intervalText)
}

# ---------------------------------------------------------------------------
# Auto-start shortcut
# ---------------------------------------------------------------------------

function Set-GvhAutoStartShortcut {
    param(
        [Parameter(Mandatory = $true)][string]$InstallDir,
        [string]$StartupDir = [Environment]::GetFolderPath('Startup')
    )
    $paths = Get-GvhShortcutPaths -InstallDir $InstallDir -StartupDir $StartupDir
    $wscript = Get-GvhWScriptPath
    $argLine = '//B //Nologo "{0}"' -f $paths.GuiLauncher
    New-GvhShortcutFile -Path $paths.AutoStartShortcut -TargetPath $wscript -Arguments $argLine -WorkingDirectory $paths.InstallDir -Description 'Launch GPU-VRAM Health Monitor at sign-in'
    return $paths.AutoStartShortcut
}

function Remove-GvhAutoStartShortcut {
    param([string]$StartupDir = [Environment]::GetFolderPath('Startup'))
    $lnk = Join-Path $StartupDir 'GPU-VRAM Health Monitor.lnk'
    return (Remove-GvhShortcutFile $lnk)
}

# ---------------------------------------------------------------------------
# Rollback journal
# ---------------------------------------------------------------------------

function New-GvhRollbackJournal {
    # Returns an ordered list of undo actions. Each entry is a PSCustomObject with Name
    # and an Undo scriptblock. Invoke-GvhRollback runs them in reverse order. The leading
    # comma suppresses pipeline enumeration so the caller receives the List object itself.
    $list = New-Object System.Collections.Generic.List[object]
    return ,$list
}

function Add-GvhRollbackAction {
    param(
        [Parameter(Mandatory = $true)]$Journal,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][scriptblock]$Undo
    )
    $Journal.Add([PSCustomObject]@{ Name = $Name; Undo = $Undo })
}

function Invoke-GvhRollback {
    param([Parameter(Mandatory = $true)]$Journal)
    # Runs each undo action in reverse order. Collects per-action success/failure and
    # never throws for an individual action so the rest still run. Returns a summary.
    $restored = New-Object System.Collections.Generic.List[string]
    $failed = New-Object System.Collections.Generic.List[string]
    for ($i = $Journal.Count - 1; $i -ge 0; $i--) {
        $entry = $Journal[$i]
        try {
            & $entry.Undo
            $restored.Add([string]$entry.Name)
        } catch {
            $failed.Add(([string]$entry.Name) + ': ' + $_.Exception.Message)
        }
    }
    return [PSCustomObject]@{
        Restored = @($restored)
        Failed = @($failed)
        Success = ($failed.Count -eq 0)
    }
}

function New-GvhStagingDirectory {
    # Creates a unique staging folder under the temp path for backups. The caller places
    # backups here so they live outside both the install target and the source folder.
    $root = [System.IO.Path]::GetTempPath()
    $dir = Join-Path $root ('GvhInstallStaging-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    return $dir
}

function Backup-GvhFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$StagingDir,
        [string]$Name
    )
    # Copies an existing file into the staging dir. Returns the backup path, or $null when
    # the source file does not exist. The name defaults to the file's leaf name.
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    if ([string]::IsNullOrWhiteSpace($Name)) { $Name = [System.IO.Path]::GetFileName($Path) }
    if (-not (Test-Path -LiteralPath $StagingDir)) { New-Item -ItemType Directory -Force -Path $StagingDir | Out-Null }
    $dest = Join-Path $StagingDir $Name
    Copy-Item -LiteralPath $Path -Destination $dest -Force
    return $dest
}

function Backup-GvhDirectory {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$StagingDir,
        [string]$Name = 'install-backup'
    )
    # Recursively copies an existing directory into the staging dir. Returns the backup
    # path, or $null when the source directory does not exist.
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { return $null }
    if (-not (Test-Path -LiteralPath $StagingDir)) { New-Item -ItemType Directory -Force -Path $StagingDir | Out-Null }
    $dest = Join-Path $StagingDir $Name
    if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force }
    Copy-Item -LiteralPath $Path -Destination $dest -Recurse -Force
    return $dest
}

function Export-GvhTaskXml {
    param(
        [Parameter(Mandatory = $true)][string]$TaskName,
        [Parameter(Mandatory = $true)][string]$StagingDir
    )
    # Exports the current definition of a scheduled task to a staging XML file. Returns the
    # file path, or $null when the task does not exist.
    $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($null -eq $existing) { return $null }
    if (-not (Test-Path -LiteralPath $StagingDir)) { New-Item -ItemType Directory -Force -Path $StagingDir | Out-Null }
    $safeName = ($TaskName -replace '[^A-Za-z0-9_-]', '_')
    $dest = Join-Path $StagingDir ('task-' + $safeName + '.xml')
    $xml = Export-ScheduledTask -TaskName $TaskName
    [System.IO.File]::WriteAllText($dest, $xml, $script:GvhUtf8NoBom)
    return $dest
}

function Restore-GvhTaskFromXml {
    param(
        [Parameter(Mandatory = $true)][string]$XmlPath,
        [Parameter(Mandatory = $true)][string]$TaskName
    )
    # Re-registers a task from a previously exported XML definition (rollback path). The
    # existing task, if any, is removed first so the restore is deterministic.
    if (-not (Test-Path -LiteralPath $XmlPath -PathType Leaf)) {
        throw ('Task backup XML not found: ' + $XmlPath)
    }
    $xml = [System.IO.File]::ReadAllText($XmlPath, [System.Text.Encoding]::UTF8)
    $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($null -ne $existing) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    }
    Register-ScheduledTask -TaskName $TaskName -Xml $xml -ErrorAction Stop | Out-Null
}

# ---------------------------------------------------------------------------
# Install engine (GUI-free orchestration reused by the wizard)
# ---------------------------------------------------------------------------

function Test-GvhMonitorGuiRunning {
    # The monitor GUI holds the single-instance mutex Local\GpuVramHealthMonitor-Panel
    # while it runs. If the mutex already exists, the GUI is open and its files are locked.
    $createdNew = $false
    try {
        $mutex = New-Object System.Threading.Mutex($true, 'Local\GpuVramHealthMonitor-Panel', [ref]$createdNew)
        if ($createdNew) {
            try { $mutex.ReleaseMutex() } catch { }
            $mutex.Dispose()
            return $false
        }
        $mutex.Dispose()
        return $true
    } catch {
        return $false
    }
}

function Copy-GvhPayload {
    param(
        [Parameter(Mandatory = $true)][string]$SourceRoot,
        [Parameter(Mandatory = $true)][string]$TargetDir
    )
    # Copies exactly the allowlist payload into the target, creating subfolders as needed.
    $src = (Get-GvhNormalizedPath $SourceRoot).TrimEnd('\')
    $tgt = (Get-GvhNormalizedPath $TargetDir).TrimEnd('\')
    if (-not (Test-Path -LiteralPath $tgt)) {
        New-Item -ItemType Directory -Force -Path $tgt | Out-Null
    }
    foreach ($rel in @(Get-GvhPayloadAllowlist)) {
        $srcFile = Join-Path $src $rel
        if (-not (Test-Path -LiteralPath $srcFile -PathType Leaf)) {
            throw ('Missing installer file: ' + $rel)
        }
        $tgtFile = Join-Path $tgt $rel
        $tgtParent = Split-Path -Path $tgtFile -Parent
        if (-not [string]::IsNullOrWhiteSpace($tgtParent) -and -not (Test-Path -LiteralPath $tgtParent)) {
            New-Item -ItemType Directory -Force -Path $tgtParent | Out-Null
        }
        Copy-Item -LiteralPath $srcFile -Destination $tgtFile -Force
    }
}

function Remove-GvhRunCopiedFiles {
    param(
        [Parameter(Mandatory = $true)][string]$TargetDir,
        [Parameter(Mandatory = $true)][string[]]$Allowlist,
        [string[]]$PreExistingSubDirs = @()
    )
    # Removes exactly the payload files a run copied into $TargetDir, plus the empty
    # top-level folders that run created. Anything that existed before the run (file
    # content, folders, or same-named folders that are not empty) is never touched.
    foreach ($rel in $Allowlist) {
        $p = Join-Path $TargetDir $rel
        if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue }
    }
    foreach ($d in @(Get-ChildItem -LiteralPath $TargetDir -Directory -Force -ErrorAction SilentlyContinue)) {
        if ($PreExistingSubDirs -contains $d.Name) { continue }
        $left = @(Get-ChildItem -LiteralPath $d.FullName -Force -Recurse -ErrorAction SilentlyContinue)
        if ($left.Count -eq 0) { Remove-Item -LiteralPath $d.FullName -Force -Recurse -ErrorAction SilentlyContinue }
    }
}

function Invoke-GvhDryRunVerification {
    param(
        [Parameter(Mandatory = $true)][string]$TargetDir,
        [int]$TimeoutSeconds = 90
    )
    # Runs the installed GUI and watchdog in -DryRun via hidden child processes, capturing
    # stdout with a timeout. Requires exit code 0, a recognizable output marker, and no
    # provider-unavailable marker (both scripts exit 0 even when the GPU cannot be read,
    # so the captured output decides). The markers match what src\Core.ps1 renders: the
    # snapshot header line and the '[watchdog]' log prefix; the failure markers are the
    # '[Unavailable]' provider tag and the 'provider=Unavailable' watchdog field.
    # Returns an array of plain-language problems (empty when verification passes).
    $problems = New-Object System.Collections.Generic.List[string]
    $tgt = (Get-GvhNormalizedPath $TargetDir).TrimEnd('\')
    $psExe = Get-GvhWindowsPowerShellPath
    $specs = @(
        [PSCustomObject]@{ Label = 'monitor'; Script = (Join-Path $tgt 'GpuVramHealth.ps1'); Marker = 'GPU-VRAM Health Snapshot'; BadMarker = '[Unavailable]' },
        [PSCustomObject]@{ Label = 'watchdog'; Script = (Join-Path $tgt 'Watch-GpuVram.ps1'); Marker = '[watchdog]'; BadMarker = 'provider=Unavailable' }
    )
    foreach ($spec in $specs) {
        if (-not (Test-Path -LiteralPath $spec.Script -PathType Leaf)) {
            $problems.Add(($spec.Label + ' script is missing from the install folder.'))
            continue
        }
        $outFile = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-verify-' + $spec.Label + '-' + [guid]::NewGuid().ToString('N') + '.txt')
        $proc = $null
        try {
            $argLine = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $spec.Script + '"'), '-DryRun')
            $proc = Start-Process -FilePath $psExe -ArgumentList $argLine -PassThru -WindowStyle Hidden -RedirectStandardOutput $outFile
            # Start-Process with redirection returns a process object whose handle is
            # not materialized; without touching it, ExitCode reads back empty even
            # after WaitForExit succeeds. Materializing the handle fixes that.
            $null = $proc.Handle
            if (-not $proc.WaitForExit($TimeoutSeconds * 1000)) {
                try { $proc.Kill() } catch { }
                $problems.Add(($spec.Label + ' check did not finish in time.'))
                continue
            }
            Start-Sleep -Milliseconds 250
            $exitCode = $proc.ExitCode
            $text = ''
            if (Test-Path -LiteralPath $outFile) {
                $text = [System.IO.File]::ReadAllText($outFile, [System.Text.Encoding]::UTF8)
            }
            if ($exitCode -ne 0) {
                $problems.Add(($spec.Label + ' check did not finish cleanly (exit code ' + $exitCode + ').'))
            } elseif ($text.IndexOf($spec.Marker, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
                $problems.Add(($spec.Label + ' check produced unexpected output.'))
            } elseif ($text.IndexOf($spec.BadMarker, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                $problems.Add(($spec.Label + ' check could not read the GPU.'))
            }
        } catch {
            $problems.Add(($spec.Label + ' check failed to run: ' + $_.Exception.Message))
        } finally {
            if ($null -ne $proc) { try { $proc.Dispose() } catch { } }
            if (Test-Path -LiteralPath $outFile) { Remove-Item -LiteralPath $outFile -Force -ErrorAction SilentlyContinue }
        }
    }
    return @($problems)
}

function Install-GvhFromSource {
    param(
        [Parameter(Mandatory = $true)][string]$SourceRoot,
        [Parameter(Mandatory = $true)][string]$TargetDir,
        [bool]$DesktopShortcut = $true,
        [bool]$StartMenu = $true,
        [bool]$BackgroundChecks = $true,
        [bool]$AutoStart = $false,
        [int]$IntervalMinutes = 5,
        [int]$Warn = 85,
        [int]$Critical = 92,
        [int]$MinFree = 1536,
        [string]$Version = $script:GvhInstallerVersion,
        [string]$DataDir = (Get-GvhDefaultDataDir),
        [string]$DesktopDir = [Environment]::GetFolderPath('Desktop'),
        [string]$ProgramsDir = [Environment]::GetFolderPath('Programs'),
        [string]$StartupDir = [Environment]::GetFolderPath('Startup'),
        [scriptblock]$OnStep = $null,
        [switch]$SimulateTaskFailure,
        [switch]$SimulateCopyFailure,
        [switch]$SimulateShortcutFailure
    )
    # Orchestrates a fresh install or a smart upgrade. Every mutating step records an undo
    # action; on any failure the journal runs in reverse and the previous install is left
    # intact. Returns a result object (never throws for an install failure). $OnStep is an
    # optional callback for progress text. $SimulateTaskFailure is a test-only seam.
    $result = [PSCustomObject]@{
        Success = $false
        Error = ''
        TargetDir = ''
        IsUpgrade = $false
        ConfigWritten = $false
        RollbackSuccess = $true
        RollbackFailed = @()
        StagingDir = ''
    }
    $src = (Get-GvhNormalizedPath $SourceRoot).TrimEnd('\')
    $tgt = (Get-GvhNormalizedPath $TargetDir).TrimEnd('\')
    $result.TargetDir = $tgt
    $journal = New-GvhRollbackJournal
    $staging = $null
    function Report-Step([string]$m) {
        if ($null -ne $OnStep) {
            # Isolate the callback's pipeline output so the engine's return value stays
            # exactly one result object, no matter what the progress callback writes.
            $null = & $OnStep $m
        }
    }

    try {
        # ---- Preflight (before anything changes) ----
        Report-Step 'Checking system requirements...'
        if (-not (Test-GvhOsSupported)) { throw 'This version of Windows is not supported. Windows 10 or Windows 11 is required.' }
        if (-not (Test-GvhPowerShell51Present)) { throw 'Windows PowerShell 5.1 was not found, so the hidden launchers cannot run.' }
        $missing = @(Get-GvhMissingPayloadFiles $src)
        if ($missing.Count -gt 0) { throw ('These installer files are missing: ' + ($missing -join ', ')) }
        $reason = Test-GvhInstallTargetValid -TargetPath $tgt -SourceRoot $src -DataDir $DataDir
        if ($reason) { throw $reason }
        if (Test-GvhMonitorGuiRunning) { throw 'The GPU-VRAM Health Monitor is running. Close it from the system tray, then run the installer again.' }

        # ---- Detect an existing (trusted) install ----
        $manifestPath = Get-GvhManifestPath $DataDir
        $existingManifest = Read-GvhInstallManifest $manifestPath
        $trust = Test-GvhManifestTrusted -Manifest $existingManifest -SourceRoot $src -DataDir $DataDir
        $isUpgrade = [bool]$trust.Trusted
        $result.IsUpgrade = $isUpgrade
        $prevInstallDir = if ($isUpgrade) { $trust.InstallDir } else { $null }
        $configPath = Join-Path $DataDir 'config.json'

        # ---- Back up previous state ----
        Report-Step 'Backing up previous settings...'
        $staging = New-GvhStagingDirectory
        $paths = Get-GvhShortcutPaths -InstallDir $tgt -DesktopDir $DesktopDir -ProgramsDir $ProgramsDir -StartupDir $StartupDir

        $dirBackup = $null
        if ($isUpgrade -and $prevInstallDir -and (Test-Path -LiteralPath $prevInstallDir -PathType Container)) {
            $dirBackup = Backup-GvhDirectory -Path $prevInstallDir -StagingDir $staging -Name 'prev-install'
        }
        $cfgBackup = Backup-GvhFile -Path $configPath -StagingDir $staging -Name 'config.json'
        $manBackup = Backup-GvhFile -Path $manifestPath -StagingDir $staging -Name 'install.json'
        $taskBackup = Export-GvhTaskXml -TaskName $script:GvhDefaultTaskName -StagingDir $staging

        # Record the pre-run state of every shortcut this install can manage: the
        # previous file (when one existed) so rollback can restore it, or $null so
        # rollback can delete the file this run created. Also record whether the
        # Start Menu folder and the install target already existed, so rollback
        # never removes folders or content that predate this run.
        $shortcutBackups = @{}
        foreach ($key in @('DesktopShortcut', 'StartMenuAppShortcut', 'StartMenuUninstallShortcut', 'AutoStartShortcut')) {
            $lnkPath = $paths.$key
            $bk = Backup-GvhFile -Path $lnkPath -StagingDir $staging -Name ('lnk-' + $key)
            $shortcutBackups[$key] = @{ Path = $lnkPath; Backup = $bk }
        }
        $startMenuDirExistedBefore = Test-Path -LiteralPath $paths.StartMenuDir
        $targetExistedBefore = Test-Path -LiteralPath $tgt
        $preExistingSubDirs = @()
        if (Test-Path -LiteralPath $tgt) {
            $preExistingSubDirs = @(Get-ChildItem -LiteralPath $tgt -Directory -Force -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
        }

        # Register every undo action BEFORE any mutating step runs, so a failure
        # partway through the copy or the shortcut creation still rolls back.
        if ($isUpgrade -and $null -ne $dirBackup) {
            $restoreDir = $dirBackup; $restoreTarget = $tgt; $restoreOriginal = $prevInstallDir
            $restoreTargetExisted = $targetExistedBefore
            $restoreAllowlist = @(Get-GvhPayloadAllowlist)
            $restorePreSubDirs = $preExistingSubDirs
            Add-GvhRollbackAction -Journal $journal -Name 'install directory' -Undo {
                if (-not (Test-Path -LiteralPath $restoreTarget)) { return }
                if ($restoreOriginal -ieq $restoreTarget) {
                    # Same folder: wipe this run's state and restore the previous
                    # install exactly from the staging backup.
                    Remove-Item -LiteralPath $restoreTarget -Recurse -Force
                    if (Test-Path -LiteralPath $restoreDir) {
                        Copy-Item -LiteralPath $restoreDir -Destination $restoreTarget -Recurse -Force
                    }
                } elseif ($restoreTargetExisted) {
                    # Different, pre-existing folder: the previous install was never
                    # modified, so remove only what this run copied there.
                    Remove-GvhRunCopiedFiles -TargetDir $restoreTarget -Allowlist $restoreAllowlist -PreExistingSubDirs $restorePreSubDirs
                } else {
                    # Different folder that this run created: remove it entirely.
                    Remove-Item -LiteralPath $restoreTarget -Recurse -Force
                }
            }.GetNewClosure()
        } else {
            $freshTarget = $tgt
            $freshTargetExisted = $targetExistedBefore
            $freshAllowlist = @(Get-GvhPayloadAllowlist)
            $freshPreSubDirs = $preExistingSubDirs
            Add-GvhRollbackAction -Journal $journal -Name 'copied files' -Undo {
                if (-not (Test-Path -LiteralPath $freshTarget)) { return }
                if ($freshTargetExisted) {
                    # The folder existed before this run: remove only what this run
                    # copied, never unrelated user content.
                    Remove-GvhRunCopiedFiles -TargetDir $freshTarget -Allowlist $freshAllowlist -PreExistingSubDirs $freshPreSubDirs
                } else {
                    Remove-Item -LiteralPath $freshTarget -Recurse -Force
                }
            }.GetNewClosure()
        }
        $rbShortcuts = $shortcutBackups
        $rbStartMenuDir = $paths.StartMenuDir
        $rbStartMenuExisted = $startMenuDirExistedBefore
        Add-GvhRollbackAction -Journal $journal -Name 'shortcuts' -Undo {
            foreach ($key in @($rbShortcuts.Keys)) {
                $info = $rbShortcuts[$key]
                if ($null -ne $info.Backup) {
                    # The shortcut existed before this run: restore the previous file.
                    if (Test-Path -LiteralPath $info.Path) { Remove-Item -LiteralPath $info.Path -Force -ErrorAction SilentlyContinue }
                    Copy-Item -LiteralPath $info.Backup -Destination $info.Path -Force
                } elseif (Test-Path -LiteralPath $info.Path) {
                    # The shortcut did not exist before this run: remove the one this
                    # run created.
                    Remove-Item -LiteralPath $info.Path -Force -ErrorAction SilentlyContinue
                }
            }
            if (-not $rbStartMenuExisted -and (Test-Path -LiteralPath $rbStartMenuDir)) {
                # The run created the Start Menu folder; remove it when empty again.
                $left = @(Get-ChildItem -LiteralPath $rbStartMenuDir -Force -ErrorAction SilentlyContinue)
                if ($left.Count -eq 0) { Remove-Item -LiteralPath $rbStartMenuDir -Force -ErrorAction SilentlyContinue }
            }
        }.GetNewClosure()

        # ---- Copy files ----
        Report-Step 'Copying program files...'
        if ($SimulateCopyFailure) {
            # Test seam: create the target folder, copy one file, then fail, so
            # rollback is proven against a partial copy.
            if (-not (Test-Path -LiteralPath $tgt)) { New-Item -ItemType Directory -Force -Path $tgt | Out-Null }
            Copy-Item -LiteralPath (Join-Path $src 'GpuVramHealth.ps1') -Destination (Join-Path $tgt 'GpuVramHealth.ps1') -Force
            throw 'Simulated payload copy failure (test injection).'
        }
        Copy-GvhPayload -SourceRoot $src -TargetDir $tgt

        # ---- Shortcuts ----
        Report-Step 'Creating shortcuts...'
        $wscript = Get-GvhWScriptPath
        $guiArgs = '//B //Nologo "{0}"' -f $paths.GuiLauncher
        $uninstallArgs = '//B //Nologo "{0}"' -f $paths.UninstallLauncher
        if ($DesktopShortcut) {
            New-GvhShortcutFile -Path $paths.DesktopShortcut -TargetPath $wscript -Arguments $guiArgs -WorkingDirectory $tgt -Description 'Launch GPU-VRAM Health Monitor'
            if ($SimulateShortcutFailure) { throw 'Simulated shortcut creation failure (test injection).' }
        }
        if ($StartMenu) {
            New-GvhShortcutFile -Path $paths.StartMenuAppShortcut -TargetPath $wscript -Arguments $guiArgs -WorkingDirectory $tgt -Description 'Launch GPU-VRAM Health Monitor'
            New-GvhShortcutFile -Path $paths.StartMenuUninstallShortcut -TargetPath $wscript -Arguments $uninstallArgs -WorkingDirectory $tgt -Description 'Uninstall GPU-VRAM Health Monitor'
        }
        if ($AutoStart) {
            New-GvhShortcutFile -Path $paths.AutoStartShortcut -TargetPath $wscript -Arguments $guiArgs -WorkingDirectory $tgt -Description 'Launch GPU-VRAM Health Monitor at sign-in'
        }
        # Reconciliation: an unchecked option removes a previously installed artifact.
        if (-not $DesktopShortcut -and (Test-Path -LiteralPath $paths.DesktopShortcut)) {
            Remove-Item -LiteralPath $paths.DesktopShortcut -Force -ErrorAction SilentlyContinue
        }
        if (-not $StartMenu) {
            foreach ($k in @('StartMenuAppShortcut', 'StartMenuUninstallShortcut')) {
                if (Test-Path -LiteralPath $paths.$k) { Remove-Item -LiteralPath $paths.$k -Force -ErrorAction SilentlyContinue }
            }
        }
        if (-not $AutoStart -and (Test-Path -LiteralPath $paths.AutoStartShortcut)) {
            Remove-Item -LiteralPath $paths.AutoStartShortcut -Force -ErrorAction SilentlyContinue
        }

        # ---- Watchdog task ----
        if ($BackgroundChecks) {
            Report-Step ('Registering background checks every ' + $IntervalMinutes + ' minutes...')
            if ($null -ne $taskBackup) {
                $rbTask = $taskBackup; $rbTaskName = $script:GvhDefaultTaskName
                # The task will be replaced; rollback restores the exported definition.
                Add-GvhRollbackAction -Journal $journal -Name 'watchdog task' -Undo {
                    Restore-GvhTaskFromXml -XmlPath $rbTask -TaskName $rbTaskName
                }.GetNewClosure()
            } else {
                # No task existed before this run, so rollback removes the one this
                # run registers (a failed registration leaves nothing to remove).
                $rbTaskName = $script:GvhDefaultTaskName
                Add-GvhRollbackAction -Journal $journal -Name 'watchdog task' -Undo {
                    if (Get-ScheduledTask -TaskName $rbTaskName -ErrorAction SilentlyContinue) {
                        Uninstall-GvhWatchdogTask -TaskName $rbTaskName | Out-Null
                    }
                }.GetNewClosure()
            }
            [void](Install-GvhWatchdogTask -WatchLauncher $paths.WatchLauncher -IntervalMinutes $IntervalMinutes -TaskName $script:GvhDefaultTaskName -SimulateTaskFailure:$SimulateTaskFailure)
        } else {
            Report-Step 'Removing background checks...'
            if ($null -ne $taskBackup) {
                $rbTask = $taskBackup; $rbTaskName = $script:GvhDefaultTaskName
                Add-GvhRollbackAction -Journal $journal -Name 'watchdog task' -Undo {
                    Restore-GvhTaskFromXml -XmlPath $rbTask -TaskName $rbTaskName
                }.GetNewClosure()
            }
            if (Get-ScheduledTask -TaskName $script:GvhDefaultTaskName -ErrorAction SilentlyContinue) {
                Uninstall-GvhWatchdogTask -TaskName $script:GvhDefaultTaskName | Out-Null
            }
        }

        # ---- Config ----
        Report-Step 'Saving settings...'
        $baseline = Get-GvhSettingsBaseline -ConfigPath $configPath
        $wizard = [PSCustomObject]@{ Warn = $Warn; Critical = $Critical; MinFree = $MinFree }
        $dirty = Test-GvhSettingsDirty -Baseline $baseline -Wizard $wizard
        # A missing OR corrupt config file always produces a fresh valid write, which
        # is what the wizard promises on the Settings page; valid files are only
        # rewritten when the wizard values actually differ from the raw baseline.
        $isFreshConfig = ($baseline.State -eq 'missing' -or $baseline.State -eq 'corrupt')
        if ($isFreshConfig -or $dirty.AnyConfigChanged) {
            if ($null -ne $cfgBackup) {
                $rbCfg = $cfgBackup; $rbCfgPath = $configPath
                Add-GvhRollbackAction -Journal $journal -Name 'config file' -Undo {
                    if (Test-Path -LiteralPath $rbCfgPath) { Remove-Item -LiteralPath $rbCfgPath -Force -ErrorAction SilentlyContinue }
                    Copy-Item -LiteralPath $rbCfg -Destination $rbCfgPath -Force
                }.GetNewClosure()
            } else {
                $rbCfgPath = $configPath
                Add-GvhRollbackAction -Journal $journal -Name 'config file' -Undo {
                    if (Test-Path -LiteralPath $rbCfgPath) { Remove-Item -LiteralPath $rbCfgPath -Force -ErrorAction SilentlyContinue }
                }.GetNewClosure()
            }
            $existingConfig = Read-GvhConfig -ConfigPath $configPath
            $updated = [PSCustomObject]@{
                gpuIndex = $existingConfig.gpuIndex
                warnUsedPercent = $Warn
                criticalUsedPercent = $Critical
                minFreeMiBWarning = $MinFree
                minProcessDisplayMiB = $existingConfig.minProcessDisplayMiB
                refreshIntervalSeconds = $existingConfig.refreshIntervalSeconds
                watchdogCooldownMinutes = $existingConfig.watchdogCooldownMinutes
                alertsPaused = $existingConfig.alertsPaused
                protectedProcesses = $existingConfig.protectedProcesses
                aiProcesses = $existingConfig.aiProcesses
                quietApps = $existingConfig.quietApps
                autoResetRules = $existingConfig.autoResetRules
            }
            [void](Save-GvhConfig -Config $updated -ConfigPath $configPath)
            $result.ConfigWritten = $true
        }

        # ---- Manifest ----
        Report-Step 'Recording install details...'
        if ($null -ne $manBackup) {
            $rbMan = $manBackup; $rbManPath = $manifestPath
            Add-GvhRollbackAction -Journal $journal -Name 'install manifest' -Undo {
                if (Test-Path -LiteralPath $rbManPath) { Remove-Item -LiteralPath $rbManPath -Force -ErrorAction SilentlyContinue }
                Copy-Item -LiteralPath $rbMan -Destination $rbManPath -Force
            }.GetNewClosure()
        } else {
            $rbManPath = $manifestPath
            Add-GvhRollbackAction -Journal $journal -Name 'install manifest' -Undo {
                if (Test-Path -LiteralPath $rbManPath) { Remove-Item -LiteralPath $rbManPath -Force -ErrorAction SilentlyContinue }
            }.GetNewClosure()
        }
        $manifest = New-GvhInstallManifest -InstallDir $tgt -DesktopShortcut $DesktopShortcut -StartMenu $StartMenu -WatchdogEnabled $BackgroundChecks -WatchdogIntervalMinutes $IntervalMinutes -AutoStart $AutoStart -Version $Version
        Write-GvhInstallManifest -Manifest $manifest -ManifestPath $manifestPath

        # ---- Verify ----
        Report-Step 'Verifying the installation...'
        $verifyProblems = @(Invoke-GvhDryRunVerification -TargetDir $tgt)
        if ($BackgroundChecks) {
            $task = Get-ScheduledTask -TaskName $script:GvhDefaultTaskName -ErrorAction SilentlyContinue
            if ($null -eq $task) {
                $verifyProblems += 'The background check task was not registered.'
            } else {
                $actualInterval = Get-GvhWatchdogTaskIntervalMinutes -TaskName $script:GvhDefaultTaskName
                if ($null -eq $actualInterval -or $actualInterval -ne $IntervalMinutes) {
                    $verifyProblems += 'The background check interval does not match the selected value.'
                }
            }
        }
        if ($verifyProblems.Count -gt 0) {
            throw ('Verification failed: ' + ($verifyProblems -join ' '))
        }

        Report-Step 'Installation complete.'
        $result.Success = $true
    } catch {
        $result.Error = $_.Exception.Message
        Report-Step 'Installation failed. Restoring previous state...'
        $rb = Invoke-GvhRollback -Journal $journal
        $result.RollbackSuccess = [bool]$rb.Success
        $result.RollbackFailed = @($rb.Failed)
    } finally {
        if ($result.Success) {
            # The staging backup is deleted only after a fully successful install.
            if ($null -ne $staging -and (Test-Path -LiteralPath $staging)) {
                Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
            }
        } else {
            # Keep the backup folder on failure so the previous state can still be
            # recovered manually; the wizard reports this path in the error dialog.
            $result.StagingDir = [string]$staging
        }
    }
    return $result
}

# ---------------------------------------------------------------------------
# Uninstall engine (GUI-free orchestration reused by the uninstaller dialog)
# ---------------------------------------------------------------------------

function Get-GvhUninstallRemovedLines {
    param([Parameter(Mandatory = $true)][string]$InstallDir)
    # The list shown in the uninstall confirmation dialog. The concatenation is
    # parenthesized on purpose: the comma operator binds tighter than +, so an
    # unparenthesized 'prefix: ' + $var followed by commas would collapse the
    # whole array literal into one space-joined string.
    return @(
        ('Install folder: ' + $InstallDir),
        'Desktop shortcut',
        'Start Menu entries (app and uninstaller)',
        'Background check scheduled task',
        'Start at sign-in shortcut',
        'Install record (install.json)'
    )
}

function Invoke-GvhUninstallRun {
    param(
        [Parameter(Mandatory = $true)][string]$InstallDir,
        [Parameter(Mandatory = $true)][string]$ManifestPath,
        [Parameter(Mandatory = $true)][string]$DataDir,
        [Parameter(Mandatory = $true)][string]$SelfPath,
        [bool]$DeleteSettings = $false,
        [string]$TaskName = $script:GvhDefaultTaskName,
        [string]$DesktopDir = [Environment]::GetFolderPath('Desktop'),
        [string]$ProgramsDir = [Environment]::GetFolderPath('Programs'),
        [string]$StartupDir = [Environment]::GetFolderPath('Startup')
    )
    # Removes a trusted install in a safe order: the scheduled task and every shortcut
    # first (so the 5-minute background check cannot fire mid-deletion), then an abort
    # while the monitor GUI is still running, then the install folder deleted from a
    # temp staging copy, then the manifest, then settings and logs only when asked.
    # $SelfPath is the uninstaller script itself, staged so the install folder can be
    # deleted from under the running process. $TaskName exists as a test-only seam;
    # the uninstaller dialog always uninstalls the default watchdog task name.
    $removed = New-Object System.Collections.Generic.List[string]
    $failed = New-Object System.Collections.Generic.List[string]

    # Defense in depth: re-apply the structural folder rules here too, so a bad or
    # tampered manifest can never hand a dangerous directory to the recursive delete
    # below. The GUI trust gate already checks these; this guard holds even if the
    # engine is called directly.
    $revalidate = Test-GvhInstallTargetValid -TargetPath $InstallDir -SourceRoot $InstallDir -DataDir $DataDir -SkipSourceConflict
    if ($null -ne $revalidate) {
        $failed.Add('install folder: ' + $revalidate)
        return [PSCustomObject]@{
            Success = $false; GuiRunning = $false; Removed = @($removed); Failed = @($failed); Remaining = @()
        }
    }

    $paths = Get-GvhShortcutPaths -InstallDir $InstallDir -DesktopDir $DesktopDir -ProgramsDir $ProgramsDir -StartupDir $StartupDir

    # 1. Task first so the 5-minute background check cannot fire mid-deletion.
    try {
        if (Uninstall-GvhWatchdogTask -TaskName $TaskName) { $removed.Add('background check task') }
    } catch {
        $failed.Add('background check task: ' + $_.Exception.Message)
    }

    # 2. Shortcuts and auto-start.
    foreach ($lnk in @($paths.DesktopShortcut, $paths.StartMenuAppShortcut, $paths.StartMenuUninstallShortcut)) {
        try {
            if (Remove-GvhShortcutFile $lnk) { $removed.Add((Split-Path -Leaf $lnk)) }
        } catch {
            $failed.Add((Split-Path -Leaf $lnk) + ': ' + $_.Exception.Message)
        }
    }
    try {
        if (Remove-GvhAutoStartShortcut -StartupDir $StartupDir) { $removed.Add('start at sign-in shortcut') }
    } catch {
        $failed.Add('start at sign-in shortcut: ' + $_.Exception.Message)
    }
    try {
        if (Test-Path -LiteralPath $paths.StartMenuDir) {
            $left = @(Get-ChildItem -LiteralPath $paths.StartMenuDir -Force -ErrorAction SilentlyContinue)
            if ($left.Count -eq 0) {
                Remove-Item -LiteralPath $paths.StartMenuDir -Force -ErrorAction Stop
                $removed.Add('Start Menu folder')
            }
        }
    } catch {
        $failed.Add('Start Menu folder: ' + $_.Exception.Message)
    }

    # 3. Abort while the monitor GUI is still running; task and shortcuts are
    #    already gone, and a re-run finishes the job.
    if (Test-GvhMonitorGuiRunning) {
        return [PSCustomObject]@{
            Success = $false; GuiRunning = $true; Removed = @($removed); Failed = @($failed); Remaining = @()
        }
    }

    # 4. Stage a copy of the uninstaller and this core, then delete the install folder.
    $stage = $null
    try {
        $stage = New-GvhStagingDirectory
        Copy-Item -LiteralPath $SelfPath -Destination (Join-Path $stage 'Uninstall-GpuVramHealth.ps1') -Force -ErrorAction Stop
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'InstallerCore.ps1') -Destination (Join-Path $stage 'InstallerCore.ps1') -Force -ErrorAction Stop
        . (Join-Path $stage 'InstallerCore.ps1')
        Remove-Item -LiteralPath $InstallDir -Recurse -Force -ErrorAction Stop
        if (Test-Path -LiteralPath $InstallDir) {
            throw 'the install folder still exists after deletion'
        }
        $removed.Add('install folder')
    } catch {
        $failed.Add('install folder: ' + $_.Exception.Message)
        $remaining = @()
        if (Test-Path -LiteralPath $InstallDir) {
            $remaining = @(Get-ChildItem -LiteralPath $InstallDir -Recurse -Force -ErrorAction SilentlyContinue |
                Select-Object -First 12 -ExpandProperty FullName)
        }
        return [PSCustomObject]@{
            Success = $false; GuiRunning = $false; Removed = @($removed); Failed = @($failed); Remaining = $remaining
        }
    } finally {
        if ($null -ne $stage -and (Test-Path -LiteralPath $stage)) {
            Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # 5. Manifest last, and only after the deletion was verified.
    try {
        if (Test-Path -LiteralPath $ManifestPath) {
            Remove-Item -LiteralPath $ManifestPath -Force -ErrorAction Stop
            if (Test-Path -LiteralPath $ManifestPath) { throw 'the install record still exists' }
        }
        $removed.Add('install record')
    } catch {
        $failed.Add('install record: ' + $_.Exception.Message)
    }

    # 6. Settings and logs only when the user asked for them.
    if ($DeleteSettings) {
        foreach ($name in @('config.json', 'watchdog-state.json')) {
            $p = Join-Path $DataDir $name
            try {
                if (Test-Path -LiteralPath $p) {
                    Remove-Item -LiteralPath $p -Force -ErrorAction Stop
                    $removed.Add($name)
                }
            } catch {
                $failed.Add($name + ': ' + $_.Exception.Message)
            }
        }
        $logsDir = Join-Path $DataDir 'logs'
        try {
            if (Test-Path -LiteralPath $logsDir) {
                Remove-Item -LiteralPath $logsDir -Recurse -Force -ErrorAction Stop
                $removed.Add('logs')
            }
        } catch {
            $failed.Add('logs: ' + $_.Exception.Message)
        }
    }

    return [PSCustomObject]@{
        Success = ($failed.Count -eq 0)
        GuiRunning = $false
        Removed = @($removed)
        Failed = @($failed)
        Remaining = @()
    }
}