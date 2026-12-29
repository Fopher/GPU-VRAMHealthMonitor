# Capture-Screenshot.ps1 - captures a clean demo screenshot for README.md.
# Uses synthetic demo data (-DemoMode) so zero personal machine data is shown.
param(
    [string]$OutPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'docs\screenshot.png')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$mainScript = Join-Path $repoRoot 'GpuVramHealth.ps1'
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

& $psExe -NoProfile -ExecutionPolicy Bypass -File $mainScript -DemoMode -CaptureScreenshotPath $OutPath
if ($LASTEXITCODE -ne 0) {
    throw ('Screenshot capture failed with exit code ' + $LASTEXITCODE)
}
if (-not (Test-Path -LiteralPath $OutPath)) {
    throw ('Screenshot file was not created: ' + $OutPath)
}
Write-Output ('Captured screenshot: ' + $OutPath + ' (' + (Get-Item -LiteralPath $OutPath).Length + ' bytes)')
exit 0
