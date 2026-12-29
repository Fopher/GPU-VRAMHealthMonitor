# GpuVramHealth.ps1 - Windows GPU VRAM health monitor, per-process viewer, and tray panel.
#
# NVIDIA GPUs use nvidia-smi for exact VRAM, temperature, power draw, and utilization.
# AMD and Intel GPUs fall back automatically to Windows registry VRAM capacity and
# WDDM performance counters with zero extra dependencies.
#
# Compatible with Windows PowerShell 5.1 and PowerShell 7+. Pure ASCII.

param(
    [switch]$DryRun,
    [string]$ConfigPath,
    [switch]$DemoMode,
    [string]$CaptureScreenshotPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:CorePath = Join-Path $PSScriptRoot 'src\Core.ps1'
$script:SettingsPath = Join-Path $PSScriptRoot 'src\SettingsDialog.ps1'
. $script:CorePath
. $script:SettingsPath

$script:DataDir = Get-GvhDefaultDataDir
if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $script:ConfigFile = Join-Path $script:DataDir 'config.json'
} else {
    $script:ConfigFile = $ConfigPath
    $cfgParent = Split-Path -Parent $ConfigPath
    if (-not [string]::IsNullOrWhiteSpace($cfgParent)) {
        $script:DataDir = $cfgParent
    }
}
$script:LogDir = Join-Path $script:DataDir 'logs'
$script:Config = Read-GvhConfig -ConfigPath $script:ConfigFile

if ($DryRun) {
    $snap = Get-GvhHealthSnapshot -Config $script:Config -DataDir $script:DataDir -DemoMode:$DemoMode
    Write-Output (Format-GvhTextReport -Snap $snap -Config $script:Config)
    exit 0
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

if (-not ('GvhNative' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class GvhNative {
    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool DestroyIcon(IntPtr hIcon);
}
"@
}

$isCapture = (-not [string]::IsNullOrWhiteSpace($CaptureScreenshotPath))
$appMutex = $null
$showEvent = $null
if (-not $isCapture) {
    $script:MutexName = 'Local\GpuVramHealthMonitor-Panel'
    $script:ShowEventName = 'Local\GpuVramHealthMonitor-Panel-Show'
    $createdNew = $false
    $appMutex = New-Object System.Threading.Mutex($true, $script:MutexName, [ref]$createdNew)
    $showEvent = New-Object System.Threading.EventWaitHandle($false, [System.EventResetMode]::AutoReset, $script:ShowEventName)
    if (-not $createdNew) {
        try { [void]$showEvent.Set() } catch { }
        try { $showEvent.Dispose() } catch { }
        try { $appMutex.Dispose() } catch { }
        exit 0
    }
}

function New-GvhTrayIcon {
    param([System.Drawing.Color]$FillColor)
    $bmp = New-Object System.Drawing.Bitmap(16, 16)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.Clear([System.Drawing.Color]::Transparent)
        $bgBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(24, 27, 33))
        $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(148, 163, 184), 1.2)
        $dotBrush = New-Object System.Drawing.SolidBrush($FillColor)
        try {
            $g.FillRectangle($bgBrush, 1, 2, 13, 11)
            $g.DrawRectangle($pen, 1, 2, 13, 11)
            $g.FillEllipse($dotBrush, 4, 4, 7, 7)
        } finally {
            $bgBrush.Dispose()
            $pen.Dispose()
            $dotBrush.Dispose()
        }
    } finally {
        $g.Dispose()
    }
    $hIcon = $bmp.GetHicon()
    $bmp.Dispose()
    try {
        return [System.Drawing.Icon]::FromHandle($hIcon).Clone()
    } finally {
        [void][GvhNative]::DestroyIcon($hIcon)
    }
}

$trayIcons = @{
    ok    = New-GvhTrayIcon -FillColor ([System.Drawing.Color]::FromArgb(74, 222, 128))
    warn  = New-GvhTrayIcon -FillColor ([System.Drawing.Color]::FromArgb(251, 191, 36))
    error = New-GvhTrayIcon -FillColor ([System.Drawing.Color]::FromArgb(248, 113, 113))
    info  = New-GvhTrayIcon -FillColor ([System.Drawing.Color]::FromArgb(56, 189, 248))
}

$bgForm = [System.Drawing.Color]::FromArgb(24, 27, 33)
$bgPanel = [System.Drawing.Color]::FromArgb(31, 36, 44)
$fgMain = [System.Drawing.Color]::FromArgb(240, 243, 248)
$fgSub = [System.Drawing.Color]::FromArgb(186, 194, 206)
$fgMuted = [System.Drawing.Color]::FromArgb(148, 163, 184)
$colPrimary = [System.Drawing.Color]::FromArgb(37, 99, 235)
$colDanger = [System.Drawing.Color]::FromArgb(185, 28, 28)
$colNeutral = [System.Drawing.Color]::FromArgb(46, 52, 64)
$colAmber = [System.Drawing.Color]::FromArgb(180, 83, 9)

$form = New-Object System.Windows.Forms.Form
$form.Text = 'GPU VRAM Health Monitor'
$form.ClientSize = New-Object System.Drawing.Size(764, 502)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MinimizeBox = $true
$form.MaximizeBox = $false
$form.Icon = $trayIcons['ok']
$form.BackColor = $bgForm
$form.ForeColor = $fgMain
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)

$lblGpu = New-Object System.Windows.Forms.Label
$lblGpu.Text = 'Reading GPU memory...'
$lblGpu.Font = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
$lblGpu.Location = New-Object System.Drawing.Point(16, 14)
$lblGpu.Size = New-Object System.Drawing.Size(732, 24)
$form.Controls.Add($lblGpu)

$bar = New-Object System.Windows.Forms.ProgressBar
$bar.Location = New-Object System.Drawing.Point(16, 44)
$bar.Size = New-Object System.Drawing.Size(732, 16)
$bar.Minimum = 0
$bar.Maximum = 100
$form.Controls.Add($bar)

$lblThresholds = New-Object System.Windows.Forms.Label
$lblThresholds.Text = 'Thresholds: loading...'
$lblThresholds.ForeColor = $fgSub
$lblThresholds.Location = New-Object System.Drawing.Point(16, 68)
$lblThresholds.Size = New-Object System.Drawing.Size(732, 20)
$form.Controls.Add($lblThresholds)

$lblWatch = New-Object System.Windows.Forms.Label
$lblWatch.Text = 'Watchdog: checking...'
$lblWatch.ForeColor = $fgMuted
$lblWatch.Font = New-Object System.Drawing.Font('Segoe UI', 8.5)
$lblWatch.Location = New-Object System.Drawing.Point(16, 90)
$lblWatch.Size = New-Object System.Drawing.Size(732, 18)
$form.Controls.Add($lblWatch)

$lblAlert = New-Object System.Windows.Forms.Label
$lblAlert.Text = ''
$lblAlert.Font = New-Object System.Drawing.Font('Segoe UI', 9.2, [System.Drawing.FontStyle]::Bold)
$lblAlert.Location = New-Object System.Drawing.Point(16, 114)
$lblAlert.Size = New-Object System.Drawing.Size(732, 34)
$form.Controls.Add($lblAlert)

$list = New-Object System.Windows.Forms.ListView
$list.Location = New-Object System.Drawing.Point(16, 154)
$list.Size = New-Object System.Drawing.Size(732, 238)
$list.View = [System.Windows.Forms.View]::Details
$list.FullRowSelect = $true
$list.MultiSelect = $false
$list.GridLines = $true
$list.BackColor = $bgPanel
$list.ForeColor = $fgMain
[void]$list.Columns.Add('PID', 78)
[void]$list.Columns.Add('Process', 250)
[void]$list.Columns.Add('Resident VRAM (MB)', 160)
[void]$list.Columns.Add('Status', 220)
$form.Controls.Add($list)

function New-GvhButton {
    param([string]$Text, [int]$X, [int]$Y, [int]$W, [System.Drawing.Color]$Bg)
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $Text
    $b.Location = New-Object System.Drawing.Point($X, $Y)
    $b.Size = New-Object System.Drawing.Size($W, 34)
    $b.FlatStyle = 'Flat'
    $b.BackColor = $Bg
    $b.ForeColor = [System.Drawing.Color]::White
    $b.FlatAppearance.BorderSize = 0
    return $b
}

$btnRefresh = New-GvhButton -Text 'Refresh' -X 16 -Y 406 -W 96 -Bg $colPrimary

$chkAuto = New-Object System.Windows.Forms.CheckBox
$chkAuto.Text = 'Auto ' + $script:Config.refreshIntervalSeconds + 's'
$chkAuto.Location = New-Object System.Drawing.Point(124, 413)
$chkAuto.Size = New-Object System.Drawing.Size(78, 22)
$chkAuto.ForeColor = [System.Drawing.Color]::FromArgb(203, 213, 225)
$chkAuto.Checked = $false

$btnKill = New-GvhButton -Text 'End Selected App' -X 212 -Y 406 -W 152 -Bg $colDanger
$btnSettings = New-GvhButton -Text 'Settings' -X 374 -Y 406 -W 112 -Bg $colNeutral
$btnCopy = New-GvhButton -Text 'Copy Report' -X 496 -Y 406 -W 122 -Bg $colNeutral
$btnLogs = New-GvhButton -Text 'Open Logs' -X 628 -Y 406 -W 120 -Bg $colNeutral

$btnPause = New-GvhButton -Text 'Pause Alerts' -X 16 -Y 450 -W 136 -Bg $colNeutral

$lblHint = New-Object System.Windows.Forms.Label
$lblHint.Text = 'Minimize (_) hides to system tray; Close (X) exits cleanly. Background watchdog is alert-only by default.'
$lblHint.ForeColor = $fgMuted
$lblHint.Font = New-Object System.Drawing.Font('Segoe UI', 8.2)
$lblHint.Location = New-Object System.Drawing.Point(166, 458)
$lblHint.Size = New-Object System.Drawing.Size(582, 22)

$form.Controls.AddRange(@(
    $btnRefresh, $chkAuto, $btnKill, $btnSettings, $btnCopy, $btnLogs, $btnPause, $lblHint
))

$trayMenu = New-Object System.Windows.Forms.ContextMenuStrip
$miOpen = New-Object System.Windows.Forms.ToolStripMenuItem('Open GPU VRAM Health Monitor')
$miOpen.Font = New-Object System.Drawing.Font($miOpen.Font, [System.Drawing.FontStyle]::Bold)
$miRefresh = New-Object System.Windows.Forms.ToolStripMenuItem('Refresh Now')
$miSep1 = New-Object System.Windows.Forms.ToolStripSeparator
$miPause = New-Object System.Windows.Forms.ToolStripMenuItem('Pause Watchdog Alerts')
$miSettings = New-Object System.Windows.Forms.ToolStripMenuItem('Settings')
$miSep2 = New-Object System.Windows.Forms.ToolStripSeparator
$miExit = New-Object System.Windows.Forms.ToolStripMenuItem('Exit')
[void]$trayMenu.Items.AddRange(@(
    $miOpen, $miRefresh, $miSep1, $miPause, $miSettings, $miSep2, $miExit
))

$trayIcon = New-Object System.Windows.Forms.NotifyIcon
$trayIcon.Icon = $trayIcons['ok']
$trayIcon.Text = 'GPU VRAM Health Monitor'
$trayIcon.ContextMenuStrip = $trayMenu
$trayIcon.Visible = (-not $isCapture)

function Set-GvhTrayTooltip {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { $Text = 'GPU VRAM Health Monitor' }
    if ($Text.Length -gt 63) { $Text = $Text.Substring(0, 60) + '...' }
    $trayIcon.Text = $Text
}

$script:LatestSnap = $null

$autoTimer = New-Object System.Windows.Forms.Timer
$autoTimer.Interval = [int]$script:Config.refreshIntervalSeconds * 1000

$refreshUi = {
    $btnRefresh.Enabled = $false
    $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
    try {
        $snap = Get-GvhHealthSnapshot -Config $script:Config -DataDir $script:DataDir -DemoMode:$DemoMode
        $script:LatestSnap = $snap

        if ($null -ne $snap.TotalMiB -and $snap.TotalMiB -gt 0 -and $null -ne $snap.UsedMiB) {
            $pct = if ($null -ne $snap.UsedPct) { [int]$snap.UsedPct } else { 0 }
            $bar.Value = [math]::Min(100, [math]::Max(0, $pct))
            $vitalParts = @()
            if ($null -ne $snap.TempC) { $vitalParts += ($snap.TempC.ToString() + 'C') }
            if ($null -ne $snap.PowerW) { $vitalParts += ($snap.PowerW.ToString() + 'W') }
            if ($null -ne $snap.UtilPct) { $vitalParts += ($snap.UtilPct.ToString() + '% GPU') }
            $vitals = if ($vitalParts.Count -gt 0) { '  |  ' + ($vitalParts -join '  ') } else { '' }
            $est = if ($snap.UsedIsEstimated) { ' est.' } else { '' }
            $lblGpu.Text = ('{0}: {1} / {2} MiB{3} ({4} free, {5}%){6}' -f $snap.GpuName, $snap.UsedMiB, $snap.TotalMiB, $est, $snap.FreeMiB, $pct, $vitals)
        } elseif ($null -ne $snap.TotalMiB -and $snap.TotalMiB -gt 0) {
            $bar.Value = 0
            $lblGpu.Text = ('{0}: {1} MiB total (usage counter unavailable)' -f $snap.GpuName, $snap.TotalMiB)
        } else {
            $bar.Value = 0
            $lblGpu.Text = 'GPU VRAM: unable to read GPU metrics'
        }

        $lblThresholds.Text = ('Thresholds: Warn {0}% / Critical {1}%  |  Min Free: {2:N0} MiB  |  Provider: {3}' -f $script:Config.warnUsedPercent, $script:Config.criticalUsedPercent, $script:Config.minFreeMiBWarning, $snap.Provider)

        $w = $snap.Watchdog
        $alertState = if ($script:Config.alertsPaused) { 'Paused' } elseif ($snap.IsQuiet) { 'Quiet (' + ($snap.ActiveQuietApps -join ', ') + ')' } else { 'Active' }
        $lblWatch.Text = ('Watchdog: {0}  |  Alerts: {1}  |  Last check: {2} ({3})  |  Last auto-reset: {4}' -f $w.TaskState, $alertState, $w.LastCheck, $w.LastStatus, $w.LastReap)

        if ($script:Config.alertsPaused) {
            $btnPause.Text = 'Resume Alerts'
            $btnPause.BackColor = $colAmber
            $miPause.Text = 'Resume Watchdog Alerts'
        } else {
            $btnPause.Text = 'Pause Alerts'
            $btnPause.BackColor = $colNeutral
            $miPause.Text = 'Pause Watchdog Alerts'
        }

        $lblAlert.Text = $snap.AlertText
        if ($snap.AlertLevel -eq 'error') {
            $lblAlert.ForeColor = [System.Drawing.Color]::FromArgb(248, 113, 113)
        } elseif ($snap.AlertLevel -eq 'warn') {
            $lblAlert.ForeColor = [System.Drawing.Color]::FromArgb(251, 191, 36)
        } elseif ($snap.AlertLevel -eq 'info') {
            $lblAlert.ForeColor = [System.Drawing.Color]::FromArgb(125, 211, 252)
        } else {
            $lblAlert.ForeColor = [System.Drawing.Color]::FromArgb(134, 239, 172)
        }

        $iconKey = if ($trayIcons.ContainsKey($snap.AlertLevel)) { $snap.AlertLevel } else { 'ok' }
        $trayIcon.Icon = $trayIcons[$iconKey]
        $form.Icon = $trayIcons[$iconKey]
        if ($null -ne $snap.UsedMiB -and $null -ne $snap.TotalMiB -and $snap.TotalMiB -gt 0) {
            Set-GvhTrayTooltip ('VRAM {0}/{1} MiB ({2}%) | {3}' -f $snap.UsedMiB, $snap.TotalMiB, $snap.UsedPct, $alertState)
        } else {
            Set-GvhTrayTooltip 'GPU VRAM Health Monitor'
        }

        if ($form.Visible) {
            $selectedPid = if ($list.SelectedItems.Count -gt 0) { [int]$list.SelectedItems[0].Tag.Pid } else { -1 }
            $list.BeginUpdate()
            try {
                $list.Items.Clear()
                foreach ($r in @($snap.Processes)) {
                    $item = New-Object System.Windows.Forms.ListViewItem([string]$r.Pid)
                    [void]$item.SubItems.Add($r.Name)
                    [void]$item.SubItems.Add(('{0:N1}' -f $r.LocalMB))
                    [void]$item.SubItems.Add($r.Status)
                    $item.Tag = $r
                    if ($r.IsAnomaly) {
                        $item.ForeColor = [System.Drawing.Color]::FromArgb(251, 191, 36)
                    } elseif ($r.IsAi) {
                        $item.ForeColor = [System.Drawing.Color]::FromArgb(125, 211, 252)
                    } elseif ($r.Protected) {
                        $item.ForeColor = [System.Drawing.Color]::FromArgb(148, 163, 184)
                    }
                    if ($r.Pid -eq $selectedPid) { $item.Selected = $true }
                    [void]$list.Items.Add($item)
                }
            } finally {
                $list.EndUpdate()
            }
        }
    } finally {
        $form.Cursor = [System.Windows.Forms.Cursors]::Default
        $btnRefresh.Enabled = $true
    }
}

$autoTimer.Add_Tick($refreshUi)
$chkAuto.Add_CheckedChanged({
    if ($chkAuto.Checked) {
        $autoTimer.Start()
    } else {
        $autoTimer.Stop()
    }
})

$btnRefresh.Add_Click($refreshUi)

$togglePauseAction = {
    $nextPaused = (-not [bool]$script:Config.alertsPaused)
    $updated = [PSCustomObject]@{
        gpuIndex = $script:Config.gpuIndex
        warnUsedPercent = $script:Config.warnUsedPercent
        criticalUsedPercent = $script:Config.criticalUsedPercent
        minFreeMiBWarning = $script:Config.minFreeMiBWarning
        minProcessDisplayMiB = $script:Config.minProcessDisplayMiB
        refreshIntervalSeconds = $script:Config.refreshIntervalSeconds
        watchdogCooldownMinutes = $script:Config.watchdogCooldownMinutes
        alertsPaused = $nextPaused
        protectedProcesses = $script:Config.protectedProcesses
        aiProcesses = $script:Config.aiProcesses
        quietApps = $script:Config.quietApps
        autoResetRules = $script:Config.autoResetRules
    }
    try {
        $script:Config = Save-GvhConfig -Config $updated -ConfigPath $script:ConfigFile
    } catch {
        [System.Windows.Forms.MessageBox]::Show(('Could not save pause state: ' + $_.Exception.Message), 'GPU VRAM Health Monitor', 'OK', 'Error') | Out-Null
    }
    & $refreshUi
}
$btnPause.Add_Click($togglePauseAction)

$openSettingsAction = {
    $wasAuto = $autoTimer.Enabled
    $autoTimer.Stop()
    try {
        $newCfg = Show-GvhSettingsDialog -Config $script:Config -ConfigPath $script:ConfigFile
        if ($null -ne $newCfg) {
            $script:Config = $newCfg
            $autoTimer.Interval = [int]$script:Config.refreshIntervalSeconds * 1000
            $chkAuto.Text = 'Auto ' + $script:Config.refreshIntervalSeconds + 's'
            & $refreshUi
        }
    } finally {
        if ($wasAuto -and $chkAuto.Checked) {
            $autoTimer.Start()
        }
    }
}
$btnSettings.Add_Click($openSettingsAction)

$btnKill.Add_Click({
    if ($list.SelectedItems.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show('Select an app in the list first.', 'GPU VRAM Health Monitor', 'OK', 'Information') | Out-Null
        return
    }
    $row = $list.SelectedItems[0].Tag
    if ($row.Protected) {
        [System.Windows.Forms.MessageBox]::Show(
            ("'{0}' (PID {1}) is protected ({2}) and cannot be ended from this button." -f $row.Name, $row.Pid, $row.Status),
            'Protected Process', 'OK', 'Warning'
        ) | Out-Null
        return
    }
    $ans = [System.Windows.Forms.MessageBox]::Show(
        ("End '{0}' (PID {1}, using {2:N1} MB resident VRAM)?`r`n`r`nUnsaved work in that app could be lost." -f $row.Name, $row.Pid, $row.LocalMB),
        'Confirm End Process', 'YesNo', 'Warning'
    )
    if ($ans -ne [System.Windows.Forms.DialogResult]::Yes) { return }
    $live = Get-Process -Id $row.Pid -ErrorAction SilentlyContinue
    if ($null -eq $live -or (Normalize-GvhProcessName $live.ProcessName) -ne (Normalize-GvhProcessName $row.Name)) {
        [System.Windows.Forms.MessageBox]::Show(
            ("PID {0} is no longer '{1}' (it exited or was recycled). Refreshing list instead." -f $row.Pid, $row.Name),
            'Process Changed', 'OK', 'Information'
        ) | Out-Null
        & $refreshUi
        return
    }
    try {
        Stop-Process -Id $row.Pid -Force -ErrorAction Stop
        Start-Sleep -Milliseconds 1200
    } catch {
        [System.Windows.Forms.MessageBox]::Show(('Could not end process: ' + $_.Exception.Message), 'GPU VRAM Health Monitor', 'OK', 'Error') | Out-Null
    }
    & $refreshUi
})

$btnCopy.Add_Click({
    if ($null -eq $script:LatestSnap) { return }
    $txt = Format-GvhTextReport -Snap $script:LatestSnap -Config $script:Config
    [System.Windows.Forms.Clipboard]::SetText($txt)
    $old = $btnCopy.Text
    $btnCopy.Text = 'Copied!'
    $form.Refresh()
    Start-Sleep -Milliseconds 700
    $btnCopy.Text = $old
})

$btnLogs.Add_Click({
    if (-not (Test-Path -LiteralPath $script:LogDir)) {
        New-Item -ItemType Directory -Force -Path $script:LogDir | Out-Null
    }
    Start-Process 'explorer.exe' -ArgumentList $script:LogDir | Out-Null
})

$appContext = New-Object System.Windows.Forms.ApplicationContext

$restoreWindow = {
    if (-not $form.Visible) { $form.Show() }
    if ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Minimized) {
        $form.WindowState = [System.Windows.Forms.FormWindowState]::Normal
    }
    $form.Activate()
    $form.BringToFront()
    & $refreshUi
}

$form.Add_Resize({
    if ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Minimized -and (-not $isCapture)) {
        $form.Hide()
    }
})

$form.Add_FormClosed({
    $appContext.ExitThread()
})

$trayIcon.Add_MouseClick({
    param($sender, $e)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
        & $restoreWindow
    }
})

$miOpen.Add_Click($restoreWindow)
$miRefresh.Add_Click($refreshUi)
$miPause.Add_Click($togglePauseAction)
$miSettings.Add_Click($openSettingsAction)
$miExit.Add_Click({
    $form.Close()
    $appContext.ExitThread()
})

$wakeTimer = $null
if (-not $isCapture) {
    $wakeTimer = New-Object System.Windows.Forms.Timer
    $wakeTimer.Interval = 500
    $wakeTimer.Add_Tick({
        try {
            if ($null -ne $showEvent -and $showEvent.WaitOne(0)) {
                & $restoreWindow
            }
        } catch { }
    })
    $wakeTimer.Start()
}

$form.Add_Shown({
    & $refreshUi
    if ($isCapture) {
        $form.TopMost = $true
        $form.Activate()
        $form.Refresh()
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 350
        [System.Windows.Forms.Application]::DoEvents()
        $parent = Split-Path -Parent $CaptureScreenshotPath
        if (-not [string]::IsNullOrWhiteSpace($parent) -and (-not (Test-Path -LiteralPath $parent))) {
            New-Item -ItemType Directory -Force -Path $parent | Out-Null
        }
        $bmp = New-Object System.Drawing.Bitmap($form.Width, $form.Height)
        try {
            $form.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
            $bmp.Save($CaptureScreenshotPath, [System.Drawing.Imaging.ImageFormat]::Png)
        } finally {
            $bmp.Dispose()
        }
        $form.Close()
    }
})

try {
    $form.Show()
    [System.Windows.Forms.Application]::Run($appContext)
} finally {
    if ($null -ne $wakeTimer) { try { $wakeTimer.Stop(); $wakeTimer.Dispose() } catch { } }
    try { $autoTimer.Stop(); $autoTimer.Dispose() } catch { }
    try { $trayIcon.Visible = $false; $trayIcon.Dispose() } catch { }
    try { $trayMenu.Dispose() } catch { }
    foreach ($ic in $trayIcons.Values) {
        try { $ic.Dispose() } catch { }
    }
    try { $form.Dispose() } catch { }
    try { $appContext.Dispose() } catch { }
    if ($null -ne $showEvent) { try { $showEvent.Dispose() } catch { } }
    if ($null -ne $appMutex) {
        try { $appMutex.ReleaseMutex() } catch { }
        try { $appMutex.Dispose() } catch { }
    }
    try { [System.Windows.Forms.Application]::Exit() } catch { }
}
exit 0
