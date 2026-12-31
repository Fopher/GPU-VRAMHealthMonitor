# Run-Tests.ps1 - zero-dependency syntax, pure-ASCII, and unit test runner.
# Runs cleanly on both Windows PowerShell 5.1 and PowerShell 7+. Pure ASCII.

param(
    [string]$RepoRoot = (Split-Path -Parent $PSScriptRoot)
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Write-Output ('PowerShell version: ' + $PSVersionTable.PSVersion.ToString())
$staticErrors = 0

# Build output (dist\) is excluded from scans so a previous build never pollutes the
# syntax or ASCII checks. The exclusion is anchored to the repo-root dist\ folder only,
# so real source files anywhere else stay visible to the scanners.
$distPattern = [regex]::Escape((Join-Path $RepoRoot 'dist')) + '\\'

# 1. PowerShell syntax check across all .ps1 and .psm1 files.
$psFiles = @(Get-ChildItem -Path $RepoRoot -Recurse -File -Include '*.ps1', '*.psm1' | Where-Object { $_.FullName -notmatch '\\\.git\\' -and $_.FullName -notmatch $distPattern })
foreach ($f in $psFiles) {
    $tokens = $null
    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
    if ($null -ne $errors -and $errors.Count -gt 0) {
        foreach ($e in $errors) {
            Write-Output ('[SYNTAX ERROR] ' + $f.FullName + ':' + $e.Extent.StartLineNumber + ' ' + $e.Message)
            $staticErrors++
        }
    }
}
Write-Output ('Syntax check scanned ' + $psFiles.Count + ' script file(s).')

# 2. Pure-ASCII check across scripts, configs, and workflow files.
$asciiFiles = @(Get-ChildItem -Path $RepoRoot -Recurse -File -Include '*.ps1', '*.psm1', '*.vbs', '*.json', '*.yml', '*.yaml', '*.txt' | Where-Object { $_.FullName -notmatch '\\\.git\\' -and $_.FullName -notmatch $distPattern })
foreach ($f in $asciiFiles) {
    $bytes = [System.IO.File]::ReadAllBytes($f.FullName)
    $badIdx = -1
    for ($i = 0; $i -lt $bytes.Length; $i++) {
        if ($bytes[$i] -gt 127) {
            $badIdx = $i
            break
        }
    }
    if ($badIdx -ge 0) {
        Write-Output ('[NON-ASCII ERROR] ' + $f.FullName + ' byte offset ' + $badIdx + ' (0x' + $bytes[$badIdx].ToString('X2') + ')')
        $staticErrors++
    }
}
Write-Output ('ASCII check scanned ' + $asciiFiles.Count + ' file(s).')

# 3. Unit tests.
. (Join-Path $RepoRoot 'src\Core.ps1')
. (Join-Path $RepoRoot 'tests\TestHarness.ps1')
Reset-GvhTestCounters

$testFiles = @(Get-ChildItem -Path (Join-Path $RepoRoot 'tests') -Filter '*.Tests.ps1' | Sort-Object Name)
foreach ($tf in $testFiles) {
    . $tf.FullName
}

Write-Output ''
Write-Output ('RESULT: Passed={0} Failed={1} StaticErrors={2}' -f $script:GvhTestPassed, $script:GvhTestFailed, $staticErrors)
if ($script:GvhTestFailed -gt 0 -or $staticErrors -gt 0) {
    exit 1
}
exit 0
