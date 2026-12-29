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
    $wscriptExe = Join-Path $env:SystemRoot 'System32\wscript.exe'
    $shell = New-Object -ComObject WScript.Shell
    $sc = $shell.CreateShortcut($shortcutPath)
    $sc.TargetPath = $wscriptExe
    $sc.Arguments = ('//B //Nologo "{0}"' -f $guiLauncher)
    $sc.WorkingDirectory = $PSScriptRoot
    $sc.Description = 'Launch GPU-VRAM Health Monitor'
    $sc.Save()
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
    if (-not (Test-Path -LiteralPath $watchLauncher)) {
        throw ('Watchdog launcher not found: ' + $watchLauncher)
    }
    if ($IntervalMinutes -lt 1 -or $IntervalMinutes -gt 60) {
        throw ('IntervalMinutes must be between 1 and 60 (got ' + $IntervalMinutes + ')')
    }
    $wscriptExe = Join-Path $env:SystemRoot 'System32\wscript.exe'
    $argLine = ('//B //Nologo "{0}"' -f $watchLauncher)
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
    Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description $desc -Force | Out-Null
    $verified = Get-ScheduledTask -TaskName $taskName
    $info = Get-ScheduledTaskInfo -TaskName $taskName
    Write-Output ('Installed scheduled task: ' + $taskName + ' (State=' + $verified.State + ', Interval=' + $IntervalMinutes + 'm, User=' + $userId + ', NextRun=' + $info.NextRunTime + ')')
}

if ($UninstallWatchdog) {
    $existing = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($null -ne $existing) {
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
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
