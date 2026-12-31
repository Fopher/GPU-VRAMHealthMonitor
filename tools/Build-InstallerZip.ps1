# Build-InstallerZip.ps1 - builds the clean setup ZIP for the public repository.
#
# Usage examples:
#   powershell -ExecutionPolicy Bypass -File .\tools\Build-InstallerZip.ps1 -Version 1.1.0
#
# Steps: clean the output folder, run the test suite (abort on failure), fail on
# unexpected or missing runtime files, stage the payload allowlist plus INSTALL.txt
# into a temp folder, compress it, verify every archive entry against the expected
# list (slash-normalized, directory entries ignored), and print the SHA-256 hash.
# Pure ASCII. Zero external dependencies.

param(
    [Parameter(Mandatory = $true)][string]$Version,
    [string]$OutputDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    # Resolved here rather than in the param default: $PSScriptRoot is not populated
    # while parameter defaults are being bound.
    $OutputDir = Join-Path $repoRoot 'dist'
}
. (Join-Path $repoRoot 'installer\InstallerCore.ps1')

# The build deletes the output folder recursively, so guard it before cleaning.
$dirReason = Test-GvhBuildOutputDirAllowed -OutputDir $OutputDir -RepoRoot $repoRoot
if ($dirReason) { throw $dirReason }

if ($Version -notmatch '^\d+\.\d+\.\d+$') {
    throw ('Version must look like 1.2.3 (got: ' + $Version + ')')
}

# 1. Clean the output folder so a previous build never leaks into this one.
if (Test-Path -LiteralPath $OutputDir) {
    Remove-Item -LiteralPath $OutputDir -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null

# 2. Test suite gate. The suite runs out-of-process because it ends with exit.
$testScript = Join-Path $repoRoot 'tools\Run-Tests.ps1'
$testProc = Start-Process -FilePath (Get-GvhWindowsPowerShellPath) `
    -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $testScript + '"')) `
    -PassThru -WindowStyle Hidden
# Start-Process with redirection does not materialize the process handle; without
# touching it the ExitCode reads back empty (same quirk as the install verify step).
$null = $testProc.Handle
if (-not $testProc.WaitForExit(600000)) {
    try { $testProc.Kill() } catch { }
    throw 'The test suite did not finish in time; aborting the build.'
}
if ($testProc.ExitCode -ne 0) {
    throw 'The test suite failed; aborting the build.'
}
Write-Output 'Test suite passed.'

# 3. Payload gates: nothing unexpected ships, nothing expected is missing.
$unexpected = @(Test-GvhRuntimeFilesAllowed -SourceRoot $repoRoot)
if ($unexpected.Count -gt 0) {
    throw ('Unexpected runtime files would ship: ' + ($unexpected -join ', '))
}
$missing = @(Get-GvhMissingPayloadFiles -SourceRoot $repoRoot)
if ($missing.Count -gt 0) {
    throw ('Missing payload files: ' + ($missing -join ', '))
}

# 4. Stage the ZIP layout, then compress.
$stage = Join-Path ([System.IO.Path]::GetTempPath()) ('gvh-zip-' + [guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Force -Path $stage | Out-Null
    foreach ($rel in @(Get-GvhPayloadAllowlist)) {
        $srcFile = Join-Path $repoRoot $rel
        $dstFile = Join-Path $stage $rel
        $parent = Split-Path -Path $dstFile -Parent
        if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
        Copy-Item -LiteralPath $srcFile -Destination $dstFile -Force
    }
    Copy-Item -LiteralPath (Join-Path $repoRoot 'installer\INSTALL.txt') -Destination (Join-Path $stage 'INSTALL.txt') -Force

    $zipPath = Join-Path $OutputDir ('GPU-VRAMHealthMonitor-' + $Version + '-Setup.zip')
    if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
    # Compress-Archive on Windows PowerShell 5.1 (and .NET Framework's
    # ZipFile.CreateFromDirectory) writes entry names with backslashes, which violates
    # the ZIP specification. Building the entries explicitly with forward-slash names
    # keeps the archive spec-compliant on both PowerShell editions.
    # On Windows PowerShell 5.1 the ZipArchive/enum types live in System.IO.Compression
    # while ZipFile lives in System.IO.Compression.FileSystem; load both when neither
    # is present. PowerShell 7 already has System.IO.Compression loaded.
    if (-not ('System.IO.Compression.ZipArchive' -as [type])) {
        Add-Type -AssemblyName System.IO.Compression
        Add-Type -AssemblyName System.IO.Compression.FileSystem
    }
    $stageNorm = (Get-GvhNormalizedPath $stage).TrimEnd('\')
    $zip = [System.IO.Compression.ZipFile]::Open($zipPath, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($file in @(Get-ChildItem -LiteralPath $stage -Recurse -File | Sort-Object FullName)) {
            $rel = $file.FullName.Substring($stageNorm.Length).TrimStart('\')
            $rel = $rel -replace '\\', '/'
            [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $zip, $file.FullName, $rel, [System.IO.Compression.CompressionLevel]::Optimal)
        }
    } finally {
        $zip.Dispose()
    }

    # 5. Verify entries: exactly the allowlist plus INSTALL.txt, slash-normalized.
    if (-not ('System.IO.Compression.ZipFile' -as [type])) {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
    }
    $zip = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
    try {
        $entries = @($zip.Entries | Where-Object { -not $_.FullName.EndsWith('/') } | ForEach-Object { $_.FullName })
    } finally {
        $zip.Dispose()
    }
    $expected = @((@(Get-GvhPayloadAllowlist | ForEach-Object { $_ -replace '\\', '/' }) + @('INSTALL.txt')) | Sort-Object)
    $actual = @($entries | Sort-Object)
    $missingEntries = @($expected | Where-Object { $actual -notcontains $_ })
    $extraEntries = @($actual | Where-Object { $expected -notcontains $_ })
    if ($missingEntries.Count -gt 0 -or $extraEntries.Count -gt 0) {
        $msg = 'ZIP entries do not match the allowlist.'
        if ($missingEntries.Count -gt 0) { $msg += ' Missing: ' + ($missingEntries -join ', ') + '.' }
        if ($extraEntries.Count -gt 0) { $msg += ' Extra: ' + ($extraEntries -join ', ') + '.' }
        throw $msg
    }
    Write-Output ('ZIP entries verified: ' + $actual.Count + ' files (allowlist plus INSTALL.txt).')

    # 6. Hash and report.
    $hash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash
    Write-Output ('ZIP: ' + $zipPath)
    Write-Output ('SHA-256: ' + $hash)
} finally {
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
}
exit 0
