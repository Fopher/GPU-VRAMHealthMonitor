# Setup-GpuVramHealth.ps1 - one-step shortcut and watchdog task setup helper.
#
# Usage examples:
#   powershell -ExecutionPolicy Bypass -File .\Setup-GpuVramHealth.ps1 -All
#   powershell -ExecutionPolicy Bypass -File .\Setup-GpuVramHealth.ps1 -Status
#   powershell -ExecutionPolicy Bypass -File .\Setup-GpuVramHealth.ps1 -UninstallAll
#
# Compatible with Windows PowerShell 5.1 and PowerShell 7+. Pure ASCII.

param(
    [switch]$All,
    [switch]$UninstallAll,
    [switch]$CreateShortcut,
    [switch]$RemoveShortcut,
    [switch]$InstallWatchdog,
    [switch]$UninstallWatchdog,
    [int]$IntervalMinutes = 5,
    [switch]$Status,
    [switch]$Verify
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'src\Core.ps1')
# Shortcut and scheduled-task logic lives in InstallerCore.ps1 so this helper and the
# GUI installer can never drift apart. Dot-sourcing is side-effect free.
. (Join-Path $PSScriptRoot 'installer\InstallerCore.ps1')

$taskName = $script:GvhDefaultTaskName
$desktopDir = [Environment]::GetFolderPath('Desktop')
$shortcutPath = Join-Path $desktopDir 'GPU-VRAM Health Monitor.lnk'
$guiLauncher = Join-Path $PSScriptRoot 'Run-GpuVramHealthHidden.vbs'
$watchLauncher = Join-Path $PSScriptRoot 'Run-WatchGpuVramHidden.vbs'
$guiScript = Join-Path $PSScriptRoot 'GpuVramHealth.ps1'
$watchScript = Join-Path $PSScriptRoot 'Watch-GpuVram.ps1'

if ($All) {
    $CreateShortcut = $true
    $InstallWatchdog = $true
    $Verify = $true
}
if ($UninstallAll) {
    $RemoveShortcut = $true
    $UninstallWatchdog = $true
}

if (-not ($CreateShortcut -or $RemoveShortcut -or $InstallWatchdog -or $UninstallWatchdog -or $Status -or $Verify)) {
    $Status = $true
}

if ($CreateShortcut) {
    if (-not (Test-Path -LiteralPath $guiLauncher)) {
        throw ('GUI launcher not found: ' + $guiLauncher)
    }
    $wscriptExe = Get-GvhWScriptPath
    New-GvhShortcutFile -Path $shortcutPath -TargetPath $wscriptExe -Arguments ('//B //Nologo "{0}"' -f $guiLauncher) -WorkingDirectory $PSScriptRoot -Description 'Launch GPU-VRAM Health Monitor'
    Write-Output ('Created Desktop shortcut: ' + $shortcutPath)
}

if ($RemoveShortcut) {
    if (Test-Path -LiteralPath $shortcutPath) {
        Remove-Item -LiteralPath $shortcutPath -Force
        Write-Output ('Removed Desktop shortcut: ' + $shortcutPath)
    } else {
        Write-Output ('Desktop shortcut not present: ' + $shortcutPath)
    }
}

if ($InstallWatchdog) {
    if (-not (Test-Path -LiteralPath $watchScript)) {
        throw ('Watch script not found: ' + $watchScript)
    }
    # Interval validation, task construction, and registration live in InstallerCore
    # (Install-GvhWatchdogTask checks the launcher exists before registering).
    $installed = Install-GvhWatchdogTask -WatchLauncher $watchLauncher -IntervalMinutes $IntervalMinutes -TaskName $taskName
    Write-Output ('Installed scheduled task: ' + $installed.TaskName + ' (State=' + $installed.State + ', Interval=' + $installed.IntervalMinutes + 'm, User=' + $installed.User + ', NextRun=' + $installed.NextRun + ')')
}

if ($UninstallWatchdog) {
    if (Uninstall-GvhWatchdogTask -TaskName $taskName) {
        Write-Output ('Removed scheduled task: ' + $taskName)
    } else {
        Write-Output ('Scheduled task not installed: ' + $taskName)
    }
}

if ($Verify) {
    Write-Output '--- Verify GUI dry-run ---'
    & $guiScript -DryRun
    Write-Output '--- Verify Watchdog dry-run ---'
    & $watchScript -DryRun
}

if ($Status) {
    $scState = if (Test-Path -LiteralPath $shortcutPath) { 'Installed (' + $shortcutPath + ')' } else { 'Not installed' }
    Write-Output ('Desktop shortcut: ' + $scState)
    $t = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($null -eq $t) {
        Write-Output ('Watchdog task (' + $taskName + '): Not installed')
    } else {
        $info = Get-ScheduledTaskInfo -TaskName $taskName -ErrorAction SilentlyContinue
        Write-Output ('Watchdog task (' + $taskName + '): ' + $t.State + ' | LastRun=' + $info.LastRunTime + ' | LastResult=' + $info.LastTaskResult + ' | NextRun=' + $info.NextRunTime)
    }
    $cfgPath = Join-Path (Get-GvhDefaultDataDir) 'config.json'
    Write-Output ('Config file: ' + $cfgPath + ' (exists=' + (Test-Path -LiteralPath $cfgPath) + ')')
}
exit 0
