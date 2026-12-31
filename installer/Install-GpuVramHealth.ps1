# Install-GpuVramHealth.ps1 - dark WinForms setup wizard for GPU-VRAM Health Monitor.
#
# Double-click entry point of the installer ZIP. Runs on the built-in Windows
# PowerShell 5.1 only (the hidden VBS launcher starts it that way). Dot-sources the
# shared core and the GUI-free installer helpers, walks the user through location,
# options, settings, and review pages, then installs with full rollback support.
# Pure ASCII. Zero external dependencies.

# ---- Launch-path guard: the wizard requires Windows PowerShell 5.1 ----
if ($PSVersionTable.PSVersion.Major -ne 5) {
    Add-Type -AssemblyName System.Windows.Forms
    [void][System.Windows.Forms.MessageBox]::Show(
        'This wizard must run with Windows PowerShell 5.1. Double-click the installer launcher, or run the script with powershell.exe.',
        'GPU-VRAM Health Monitor',
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Warning)
    exit 1
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\src\Core.ps1')
. (Join-Path $PSScriptRoot '.\InstallerCore.ps1')

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# ---------------------------------------------------------------------------
# Dark palette (duplicated from src\SettingsDialog.ps1, whose helpers are
# function-local and cannot be dot-sourced).
# ---------------------------------------------------------------------------

$script:BgForm = [System.Drawing.Color]::FromArgb(24, 27, 33)
$script:BgInput = [System.Drawing.Color]::FromArgb(31, 36, 44)
$script:BgPanel = [System.Drawing.Color]::FromArgb(28, 32, 40)
$script:FgMain = [System.Drawing.Color]::FromArgb(240, 243, 248)
$script:FgMuted = [System.Drawing.Color]::FromArgb(148, 163, 184)
$script:ColPrimary = [System.Drawing.Color]::FromArgb(37, 99, 235)
$script:ColNeutral = [System.Drawing.Color]::FromArgb(46, 52, 64)
$script:ColError = [System.Drawing.Color]::FromArgb(248, 113, 113)
$script:ColOk = [System.Drawing.Color]::FromArgb(74, 222, 128)
$script:ColLink = [System.Drawing.Color]::FromArgb(147, 180, 255)

# ---------------------------------------------------------------------------
# Dotted-underline info link control. WinForms has no native dotted underline,
# so a small C# control draws a dotted line beneath the text and shows a hand
# cursor. Verified to compile and render on Windows PowerShell 5.1.
# ---------------------------------------------------------------------------

if (-not ('GvhInfoLink' -as [type])) {
    Add-Type -ReferencedAssemblies @('System', 'System.Core', 'System.Drawing', 'System.Windows.Forms') -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

public class GvhInfoLink : Label {
    private bool _hover;
    public GvhInfoLink() {
        this.AutoSize = true;
        this.Cursor = Cursors.Hand;
        this.LinkColor = Color.FromArgb(147, 180, 255);
        this.UnderlineGap = 1;
    }
    public Color LinkColor { get; set; }
    public int UnderlineGap { get; set; }
    protected override void OnPaint(PaintEventArgs e) {
        base.OnPaint(e);
        Color c = this.LinkColor;
        if (_hover) { c = ControlPaint.Light(c, 0.25f); }
        using (var pen = new Pen(c, 1f)) {
            pen.DashStyle = DashStyle.Dot;
            int y = this.Height - 1 - this.UnderlineGap;
            if (y < 1) { y = 1; }
            e.Graphics.DrawLine(pen, 1, y, this.Width - 2, y);
        }
    }
    protected override void OnMouseEnter(EventArgs e) {
        base.OnMouseEnter(e);
        _hover = true;
        this.Invalidate();
    }
    protected override void OnMouseLeave(EventArgs e) {
        base.OnMouseLeave(e);
        _hover = false;
        this.Invalidate();
    }
}
'@
}

# ---------------------------------------------------------------------------
# Control factories
# ---------------------------------------------------------------------------

function New-WizLabel {
    param([string]$Text, [int]$X, [int]$Y, [int]$W = 400, [int]$H = 20, [bool]$Bold = $false, [double]$Size = 9.0)
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $Text
    $l.Location = New-Object System.Drawing.Point($X, $Y)
    $l.Size = New-Object System.Drawing.Size($W, $H)
    $l.ForeColor = $script:FgMain
    if ($Bold) {
        $l.Font = New-Object System.Drawing.Font('Segoe UI', $Size, [System.Drawing.FontStyle]::Bold)
    } else {
        $l.Font = New-Object System.Drawing.Font('Segoe UI', $Size)
    }
    return $l
}

function New-WizButton {
    param([string]$Text, [int]$X, [int]$Y, [int]$W = 96, [object]$Bg = $null)
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $Text
    $b.Location = New-Object System.Drawing.Point($X, $Y)
    $b.Size = New-Object System.Drawing.Size($W, 32)
    $b.FlatStyle = 'Flat'
    if ($null -eq $Bg) { $b.BackColor = $script:ColNeutral } else { $b.BackColor = [System.Drawing.Color]$Bg }
    $b.ForeColor = [System.Drawing.Color]::White
    $b.FlatAppearance.BorderSize = 0
    return $b
}

function New-WizCheck {
    param([string]$Text, [int]$X, [int]$Y, [int]$W = 560, [bool]$Checked = $false)
    $c = New-Object System.Windows.Forms.CheckBox
    $c.Text = $Text
    $c.Location = New-Object System.Drawing.Point($X, $Y)
    $c.Size = New-Object System.Drawing.Size($W, 24)
    $c.ForeColor = $script:FgMain
    $c.Checked = $Checked
    return $c
}

function New-WizNumeric {
    param([int]$Val, [int]$Min, [int]$Max, [int]$X, [int]$Y, [int]$W = 90, [bool]$Thousands = $false)
    $n = New-Object System.Windows.Forms.NumericUpDown
    $n.Location = New-Object System.Drawing.Point($X, $Y)
    $n.Size = New-Object System.Drawing.Size($W, 26)
    $n.Minimum = $Min
    $n.Maximum = $Max
    $n.Value = [math]::Min($Max, [math]::Max($Min, $Val))
    $n.BackColor = $script:BgInput
    $n.ForeColor = $script:FgMain
    if ($Thousands) { $n.ThousandsSeparator = $true }
    return $n
}

function New-InfoLink {
    param([string]$Text, [int]$X, [int]$Y)
    $l = New-Object GvhInfoLink
    $l.Text = $Text
    $l.Location = New-Object System.Drawing.Point($X, $Y)
    $l.Font = New-Object System.Drawing.Font('Segoe UI', 9.0)
    $l.ForeColor = $script:ColLink
    return $l
}

# ---------------------------------------------------------------------------
# Gather state before building the UI
# ---------------------------------------------------------------------------

$dataDir = Get-GvhDefaultDataDir
$configPath = Join-Path $dataDir 'config.json'
$manifestPath = Get-GvhManifestPath -DataDir $dataDir
$srcRoot = (Get-GvhNormalizedPath (Join-Path $PSScriptRoot '..')).TrimEnd('\')
$defaultTarget = [System.IO.Path]::Combine($env:LOCALAPPDATA, 'Programs', 'GPU-VRAM Health Monitor')

# The monitor GUI holds a single-instance mutex while it runs. Ask the user to
# close it first so file copies never collide with locked files.
if (Test-GvhMonitorGuiRunning) {
    [void][System.Windows.Forms.MessageBox]::Show(
        'The GPU-VRAM Health Monitor is still running. Close it from the system tray, then run the installer again.',
        'GPU-VRAM Health Monitor',
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Information)
    exit 0
}

$existingManifest = Read-GvhInstallManifest -ManifestPath $manifestPath
$trust = Test-GvhManifestTrusted -Manifest $existingManifest -SourceRoot $srcRoot -DataDir $dataDir
$baseline = Get-GvhSettingsBaseline -ConfigPath $configPath

# Interval baseline: the manifest mirrors the task interval for trusted upgrades;
# otherwise an existing watchdog task (from a pre-manifest install) is the source.
$baselineInterval = 5
if ($trust.Trusted) {
    $comp = $null
    try { $comp = $existingManifest.components } catch { $comp = $null }
    if ($null -ne $comp) {
        try {
            $bi = [int]$comp.watchdogIntervalMinutes
            if ($bi -ge 1 -and $bi -le 60) { $baselineInterval = $bi }
        } catch {
            # Manifest value unreadable; the 5-minute default above stands.
        }
    }
} else {
    $taskInterval = Get-GvhWatchdogTaskIntervalMinutes -TaskName $script:GvhDefaultTaskName
    if ($null -ne $taskInterval -and $taskInterval -ge 1 -and $taskInterval -le 60) { $baselineInterval = $taskInterval }
}

$wizardSettings = Get-GvhWizardInitialSettings -Baseline $baseline -Interval $baselineInterval

# Component prefill: a trusted manifest wins on upgrade. On a fresh install (or
# an untrusted record) the plan defaults apply: desktop shortcut, Start Menu
# entry, and background checks ticked; auto-start off.
$preDesktop = $true
$preStartMenu = $true
$preWatchdog = $true
$preAutoStart = $false
if ($trust.Trusted) {
    $comp = $null
    try { $comp = $existingManifest.components } catch { $comp = $null }
    if ($null -ne $comp) {
        try {
            $preDesktop = [bool]$comp.desktopShortcut
            $preStartMenu = [bool]$comp.startMenu
            $preWatchdog = [bool]$comp.watchdogEnabled
            $preAutoStart = [bool]$comp.autoStart
        } catch {
            # Manifest component fields unreadable; the plan defaults above stand.
        }
    }
}

$targetText = $defaultTarget
if ($trust.Trusted -and -not [string]::IsNullOrWhiteSpace($trust.InstallDir)) {
    $targetText = $trust.InstallDir
}

$script:InstallResult = $null
$script:WizardStage = $null

# If the wizard runs from inside an installed copy (source root overlaps the
# trusted install folder), stage a throwaway copy of the payload now so the
# source is never overwritten under itself and folder validation stays honest.
if ($trust.Trusted -and -not [string]::IsNullOrWhiteSpace($trust.InstallDir) -and (Test-GvhPathsConflict $srcRoot $trust.InstallDir)) {
    $script:WizardStage = Join-Path ([System.IO.Path]::GetTempPath()) ('GvhWizardStage-' + [guid]::NewGuid().ToString('N'))
    Copy-GvhPayload -SourceRoot $srcRoot -TargetDir $script:WizardStage
    $srcRoot = (Get-GvhNormalizedPath $script:WizardStage).TrimEnd('\')
}

# ---------------------------------------------------------------------------
# Form shell
# ---------------------------------------------------------------------------

$form = New-Object System.Windows.Forms.Form
$form.Text = 'GPU-VRAM Health Monitor Setup'
# ClientSize, not Size: the page panels (416 tall) plus the 64-tall nav bar are laid
# out for a 480-pixel client height, while Form.Size includes the caption and frame.
# Setting ClientSize keeps the nav buttons fully inside the window at any DPI.
$form.ClientSize = New-Object System.Drawing.Size(640, 480)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.MinimizeBox = $false
$form.BackColor = $script:BgForm
$form.ForeColor = $script:FgMain
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9.0)

function New-PagePanel {
    $p = New-Object System.Windows.Forms.Panel
    $p.Location = New-Object System.Drawing.Point(0, 0)
    $p.Size = New-Object System.Drawing.Size(640, 416)
    $p.BackColor = $script:BgForm
    $p.Visible = $false
    return $p
}

$pageWelcome = New-PagePanel
$pageLocation = New-PagePanel
$pageOptions = New-PagePanel
$pageSettings = New-PagePanel
$pageReview = New-PagePanel
$pageInstalling = New-PagePanel
$pageFinish = New-PagePanel
$pages = [ordered]@{
    Welcome = $pageWelcome
    Location = $pageLocation
    Options = $pageOptions
    Settings = $pageSettings
    Review = $pageReview
    Installing = $pageInstalling
    Finish = $pageFinish
}

# ---------------------------------------------------------------------------
# Page 1: Welcome
# ---------------------------------------------------------------------------

[void]$pageWelcome.Controls.Add((New-WizLabel 'Welcome to GPU-VRAM Health Monitor' 24 24 592 30 $true 14))
[void]$pageWelcome.Controls.Add((New-WizLabel 'This wizard installs the GPU VRAM health monitor for your user account.' 24 62 592 22))
[void]$pageWelcome.Controls.Add((New-WizLabel 'The monitor watches video memory (VRAM) use on your GPU, shows a live panel, and can alert you before VRAM runs out.' 24 90 592 40))
[void]$pageWelcome.Controls.Add((New-WizLabel 'No administrator password is needed and nothing is sent over the network.' 24 132 592 22))

$securityPanel = New-Object System.Windows.Forms.Panel
$securityPanel.Location = New-Object System.Drawing.Point(24, 176)
$securityPanel.Size = New-Object System.Drawing.Size(592, 96)
$securityPanel.BackColor = $script:BgPanel
[void]$pageWelcome.Controls.Add($securityPanel)
[void]$securityPanel.Controls.Add((New-WizLabel 'A note about Windows security prompts' 12 10 568 20 $true))
[void]$securityPanel.Controls.Add((New-WizLabel 'Windows might show a security prompt the first time this installer runs. That is normal for scripts downloaded from the internet. You can review the files before running them. The installer only changes your user account: program files, shortcuts, and one background check task.' 12 34 568 56))

# ---------------------------------------------------------------------------
# Page 2: Location
# ---------------------------------------------------------------------------

$locBanner = New-Object System.Windows.Forms.Panel
$locBanner.Location = New-Object System.Drawing.Point(24, 16)
$locBanner.Size = New-Object System.Drawing.Size(592, 40)
$locBanner.BackColor = $script:BgPanel
$locBanner.Visible = $false
[void]$pageLocation.Controls.Add($locBanner)
$locBannerText = New-WizLabel '' 12 10 568 20
[void]$locBanner.Controls.Add($locBannerText)

[void]$pageLocation.Controls.Add((New-WizLabel 'Where should the monitor be installed?' 24 68 592 26 $true 11))
[void]$pageLocation.Controls.Add((New-WizLabel 'Install folder' 24 104 200 20))
$txtTarget = New-Object System.Windows.Forms.TextBox
$txtTarget.Location = New-Object System.Drawing.Point(24, 128)
$txtTarget.Size = New-Object System.Drawing.Size(488, 26)
$txtTarget.BackColor = $script:BgInput
$txtTarget.ForeColor = $script:FgMain
$txtTarget.BorderStyle = 'FixedSingle'
$txtTarget.Text = $targetText
[void]$pageLocation.Controls.Add($txtTarget)

$btnBrowse = New-WizButton 'Browse...' 520 127 96
[void]$pageLocation.Controls.Add($btnBrowse)

$locError = New-WizLabel '' 24 162 592 20
$locError.ForeColor = $script:ColError
$locError.Visible = $false
[void]$pageLocation.Controls.Add($locError)

[void]$pageLocation.Controls.Add((New-WizLabel ('The default folder is inside your user profile: ' + $defaultTarget) 24 190 592 40))
[void]$pageLocation.Controls.Add((New-WizLabel 'You can keep the default or pick any folder you can write to.' 24 232 592 20))

if ($trust.Trusted) {
    $locBanner.Visible = $true
    $locBannerText.Text = 'An existing installation was found. The folder above was prefilled from it.'
} elseif ($null -ne $existingManifest) {
    $locBanner.Visible = $true
    $locBannerText.Text = 'An install record was found but could not be trusted, so this will be treated as a fresh install. Nothing will be deleted.'
}

# ---------------------------------------------------------------------------
# Page 3: Options
# ---------------------------------------------------------------------------

[void]$pageOptions.Controls.Add((New-WizLabel 'What should be set up?' 24 24 592 26 $true 11))
$chkDesktop = New-WizCheck 'Desktop shortcut' 24 64 560 $preDesktop
$chkStartMenu = New-WizCheck 'Start Menu entry (with the uninstaller)' 24 116 560 $preStartMenu
$chkWatchdog = New-WizCheck 'Background checks (alerts when VRAM gets low)' 24 168 560 $preWatchdog
$chkAutoStart = New-WizCheck 'Start the monitor when I sign in to Windows' 24 220 560 $preAutoStart
[void]$pageOptions.Controls.Add($chkDesktop)
[void]$pageOptions.Controls.Add($chkStartMenu)
[void]$pageOptions.Controls.Add($chkWatchdog)
[void]$pageOptions.Controls.Add($chkAutoStart)
[void]$pageOptions.Controls.Add((New-WizLabel 'Background checks run as a scheduled task for your user and never close any program on their own.' 24 264 592 40))
[void]$pageOptions.Controls.Add((New-WizLabel 'On an upgrade, turning an option off removes the item it installed.' 24 306 592 20))

# ---------------------------------------------------------------------------
# Page 4: Settings
# ---------------------------------------------------------------------------

[void]$pageSettings.Controls.Add((New-WizLabel 'Alert settings' 24 20 592 26 $true 11))
[void]$pageSettings.Controls.Add((New-WizLabel 'These values are saved with the monitor. You can change them later in its settings dialog.' 24 50 592 20))

$setRows = @(
    [PSCustomObject]@{ Label = 'Warning level (%)'; Key = 'Warn'; Tip = 'The monitor starts showing a warning when VRAM use passes this percent. 85 percent is a good default for most games and apps. Lower it if you like early headroom, or raise it if warnings appear while everything still runs smoothly.' },
    [PSCustomObject]@{ Label = 'Critical level (%)'; Key = 'Critical'; Tip = 'The monitor shows a critical alert when VRAM use passes this percent. It must be higher than the warning level. 92 percent works well with the default warning level. Raise the warning level first if you need a higher critical level.' },
    [PSCustomObject]@{ Label = 'Minimum free VRAM (MiB)'; Key = 'MinFree'; Tip = 'The monitor warns when free VRAM drops below this amount, even if the used percent is still low. 1536 MiB is a good default. Lower it for GPUs with a lot of memory, or raise it if large games stutter before the percent alerts fire.' },
    [PSCustomObject]@{ Label = 'Background check interval (minutes)'; Key = 'Interval'; Tip = 'How often the background check runs, in minutes. 5 minutes reacts quickly while staying lightweight. You can raise it to 10 or 15 minutes for less frequent checks, or lower it to 1 or 2 minutes for very responsive alerts.' }
)

$numericBoxes = @{}
$infoLinks = @{}
$rowY = 84
foreach ($row in $setRows) {
    [void]$pageSettings.Controls.Add((New-WizLabel $row.Label 24 $rowY 300 22))
    $min = 10; $max = 99; $thousands = $false
    if ($row.Key -eq 'Critical') { $min = 11; $max = 100 }
    if ($row.Key -eq 'MinFree') { $min = 0; $max = 65536; $thousands = $true }
    if ($row.Key -eq 'Interval') { $min = 1; $max = 60 }
    $val = 50
    if ($row.Key -eq 'Warn') { $val = $wizardSettings.Warn }
    if ($row.Key -eq 'Critical') { $val = $wizardSettings.Critical }
    if ($row.Key -eq 'MinFree') { $val = $wizardSettings.MinFree }
    if ($row.Key -eq 'Interval') { $val = $wizardSettings.Interval }
    $num = New-WizNumeric -Val $val -Min $min -Max $max -X 330 -Y ($rowY - 2) -Thousands $thousands
    $numericBoxes[$row.Key] = $num
    [void]$pageSettings.Controls.Add($num)
    $link = New-InfoLink -Text 'What is this?' -X 440 -Y ($rowY + 2)
    $infoLinks[$row.Key] = $link
    [void]$pageSettings.Controls.Add($link)
    $rowY += 44
}

$setMigration = New-WizLabel '' 24 272 592 40
$setMigration.ForeColor = $script:ColOk
$setMigration.Visible = $false
[void]$pageSettings.Controls.Add($setMigration)

$setCorrupt = New-WizLabel '' 24 316 592 40
$setCorrupt.ForeColor = $script:ColError
$setCorrupt.Visible = $false
[void]$pageSettings.Controls.Add($setCorrupt)

$setError = New-WizLabel '' 24 360 592 40
$setError.ForeColor = $script:ColError
$setError.Visible = $false
[void]$pageSettings.Controls.Add($setError)

if ($wizardSettings.MigratedCritical) {
    $setMigration.Visible = $true
    $setMigration.Text = 'Your saved critical level was not higher than the warning level, so it was raised automatically. You can adjust it here.'
}
if ($baseline.State -eq 'corrupt') {
    $setCorrupt.Visible = $true
    $setCorrupt.Text = 'The current settings file could not be read, so default values are shown. Finishing the install writes a new settings file.'
}

foreach ($key in @($infoLinks.Keys)) {
    $row = $setRows | Where-Object { $_.Key -eq $key } | Select-Object -First 1
    # Carry the per-row content on the control's Tag so each handler reads its
    # own values at click time (script-scope loop variables would all end up
    # showing the last row). Note: .NET event script blocks get $this (the
    # raising control) and $args, but NOT $sender, and Set-StrictMode makes
    # reading an unset $sender a hard error.
    $infoLinks[$key].Tag = [PSCustomObject]@{ Label = [string]$row.Label; Tip = [string]$row.Tip }
    $infoLinks[$key].Add_Click({
        $data = $this.Tag
        $dlg = New-Object System.Windows.Forms.Form
        $dlg.Text = 'About this setting'
        # ClientSize so the OK button (ends at y=220) stays inside the client area;
        # Form.Size would include the caption and frame and clip it.
        $dlg.ClientSize = New-Object System.Drawing.Size(460, 224)
        $dlg.StartPosition = 'CenterParent'
        $dlg.FormBorderStyle = 'FixedDialog'
        $dlg.MaximizeBox = $false
        $dlg.MinimizeBox = $false
        $dlg.BackColor = $script:BgForm
        $dlg.ForeColor = $script:FgMain
        $dlg.Font = New-Object System.Drawing.Font('Segoe UI', 9.0)
        $lbl = New-WizLabel ([string]$data.Label) 16 14 428 24 $true 11
        $dlg.Controls.Add($lbl)
        $body = New-WizLabel ([string]$data.Tip) 16 46 428 130
        $dlg.Controls.Add($body)
        $ok = New-WizButton 'OK' 348 188 96 $script:ColPrimary
        $dlg.Controls.Add($ok)
        $ok.Add_Click({ $dlg.Close() })
        # Enter or Esc closes the single-action modal.
        $dlg.AcceptButton = $ok
        $dlg.CancelButton = $ok
        [void]$dlg.ShowDialog($form)
        $dlg.Dispose()
    })
}

# ---------------------------------------------------------------------------
# Page 5: Review
# ---------------------------------------------------------------------------

[void]$pageReview.Controls.Add((New-WizLabel 'Ready to install' 24 20 592 26 $true 11))
$txtReview = New-Object System.Windows.Forms.TextBox
$txtReview.Location = New-Object System.Drawing.Point(24, 56)
$txtReview.Size = New-Object System.Drawing.Size(592, 300)
$txtReview.BackColor = $script:BgInput
$txtReview.ForeColor = $script:FgMain
$txtReview.BorderStyle = 'FixedSingle'
$txtReview.Multiline = $true
$txtReview.ReadOnly = $true
$txtReview.ScrollBars = 'Vertical'
$txtReview.Font = New-Object System.Drawing.Font('Segoe UI', 9.0)
[void]$pageReview.Controls.Add($txtReview)

# ---------------------------------------------------------------------------
# Page 6: Installing
# ---------------------------------------------------------------------------

[void]$pageInstalling.Controls.Add((New-WizLabel 'Installing GPU-VRAM Health Monitor...' 24 20 592 26 $true 11))
$progressInstall = New-Object System.Windows.Forms.ProgressBar
$progressInstall.Location = New-Object System.Drawing.Point(24, 54)
$progressInstall.Size = New-Object System.Drawing.Size(592, 12)
$progressInstall.Style = [System.Windows.Forms.ProgressBarStyle]::Marquee
[void]$pageInstalling.Controls.Add($progressInstall)
$txtLog = New-Object System.Windows.Forms.TextBox
$txtLog.Location = New-Object System.Drawing.Point(24, 78)
$txtLog.Size = New-Object System.Drawing.Size(592, 280)
$txtLog.BackColor = $script:BgInput
$txtLog.ForeColor = $script:FgMuted
$txtLog.BorderStyle = 'FixedSingle'
$txtLog.Multiline = $true
$txtLog.ReadOnly = $true
$txtLog.ScrollBars = 'Vertical'
$txtLog.Font = New-Object System.Drawing.Font('Segoe UI', 9.0)
[void]$pageInstalling.Controls.Add($txtLog)

# ---------------------------------------------------------------------------
# Page 7: Finish
# ---------------------------------------------------------------------------

[void]$pageFinish.Controls.Add((New-WizLabel 'GPU-VRAM Health Monitor is installed.' 24 40 592 30 $true 13))
$finishDetail = New-WizLabel '' 24 82 592 120
[void]$pageFinish.Controls.Add($finishDetail)
$btnOpenMonitor = New-WizButton 'Open Monitor' 24 220 140 $script:ColPrimary
$btnFinishClose = New-WizButton 'Close' 176 220 96
[void]$pageFinish.Controls.Add($btnOpenMonitor)
[void]$pageFinish.Controls.Add($btnFinishClose)

# ---------------------------------------------------------------------------
# Navigation bar
# ---------------------------------------------------------------------------

$navBar = New-Object System.Windows.Forms.Panel
$navBar.Location = New-Object System.Drawing.Point(0, 416)
$navBar.Size = New-Object System.Drawing.Size(640, 64)
$navBar.BackColor = $script:BgForm
$form.Controls.Add($navBar)

$btnBack = New-WizButton 'Back' 24 16 96
$btnNext = New-WizButton 'Next' 424 16 96 $script:ColPrimary
$btnCancel = New-WizButton 'Cancel' 528 16 96
$navBar.Controls.Add($btnBack)
$navBar.Controls.Add($btnNext)
$navBar.Controls.Add($btnCancel)
# Esc cancels the wizard, matching the CancelButton wiring in src\SettingsDialog.ps1.
$form.CancelButton = $btnCancel

foreach ($p in $pages.Values) { $form.Controls.Add($p) }

$script:CurrentPage = 'Welcome'
$pageOrder = @('Welcome', 'Location', 'Options', 'Settings', 'Review')

function Show-Page {
    param([string]$Name)
    foreach ($key in $pages.Keys) { $pages[$key].Visible = ($key -eq $Name) }
    $script:CurrentPage = $Name
    $btnBack.Visible = $true
    $btnNext.Visible = $true
    $btnCancel.Visible = $true
    $btnBack.Enabled = $true
    $btnNext.Enabled = $true
    $btnCancel.Enabled = $true
    switch ($Name) {
        'Welcome' { $btnBack.Enabled = $false }
        'Review' { $btnNext.Text = 'Install' }
        'Installing' {
            $btnBack.Visible = $false
            $btnNext.Visible = $false
            $btnCancel.Enabled = $false
        }
        'Finish' {
            $btnBack.Visible = $false
            $btnNext.Visible = $false
            $btnCancel.Visible = $false
        }
    }
    if ($Name -ne 'Review') { $btnNext.Text = 'Next' }
}

function Get-ReviewSummary {
    $warn = [int]$numericBoxes['Warn'].Value
    $crit = [int]$numericBoxes['Critical'].Value
    $minFree = [int]$numericBoxes['MinFree'].Value
    $interval = [int]$numericBoxes['Interval'].Value
    $wizard = [PSCustomObject]@{ Warn = $warn; Critical = $crit; MinFree = $minFree }
    $dirty = Test-GvhSettingsDirty -Baseline $baseline -Wizard $wizard
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('Install folder: ' + $txtTarget.Text.Trim())
    if ($trust.Trusted) {
        $lines.Add('This is an upgrade of an existing install.')
    } else {
        $lines.Add('This is a fresh install.')
    }
    $lines.Add('')
    $lines.Add('Desktop shortcut: ' + $(if ($chkDesktop.Checked) { 'yes' } else { 'no' }))
    $lines.Add('Start Menu entry: ' + $(if ($chkStartMenu.Checked) { 'yes' } else { 'no' }))
    if ($chkWatchdog.Checked) {
        $intervalNote = 'yes, every ' + $interval + ' minutes'
        if ($baselineInterval -ne $interval) { $intervalNote += ' (will change)' }
        $lines.Add('Background checks: ' + $intervalNote)
    } else {
        $lines.Add('Background checks: no (the scheduled task will be removed)')
    }
    $lines.Add('Start at sign-in: ' + $(if ($chkAutoStart.Checked) { 'yes' } else { 'no' }))
    $lines.Add('')
    $lines.Add('Warning level: ' + $warn + ' percent' + $(if ($dirty.WarnChanged) { ' (will change)' } else { ' (unchanged)' }))
    $lines.Add('Critical level: ' + $crit + ' percent' + $(if ($dirty.CriticalChanged) { ' (will change)' } else { ' (unchanged)' }))
    $lines.Add('Minimum free VRAM: ' + $minFree + ' MiB' + $(if ($dirty.MinFreeChanged) { ' (will change)' } else { ' (unchanged)' }))
    $lines.Add('')
    if ($baseline.State -eq 'corrupt') {
        $lines.Add('Settings file: a new file will be written (the current file could not be read).')
    } elseif ($baseline.State -eq 'missing' -or $dirty.AnyConfigChanged) {
        $lines.Add('Settings file: will be written with the values above.')
    } else {
        $lines.Add('Settings file: will be left untouched.')
    }
    return @($lines)
}

function Show-SettingsError {
    param([string]$Message, $FocusControl = $null)
    $setError.Text = $Message
    $setError.Visible = $true
    if ($null -ne $FocusControl) { $FocusControl.Focus() }
}

# ---------------------------------------------------------------------------
# Page events
# ---------------------------------------------------------------------------

$btnBrowse.Add_Click({
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = 'Choose the install folder'
    $dialog.ShowNewFolderButton = $true
    try { $dialog.RootFolder = [Environment+SpecialFolder]::UserProfile } catch {
        # Not all hosts allow pinning the root folder; the default selection stands.
    }
    $current = $txtTarget.Text.Trim()
    if (-not [string]::IsNullOrWhiteSpace($current) -and (Test-Path -LiteralPath $current)) {
        $dialog.SelectedPath = $current
    } else {
        $dialog.SelectedPath = $defaultTarget
    }
    if ($dialog.ShowDialog($form) -eq [System.Windows.Forms.DialogResult]::OK) {
        $txtTarget.Text = $dialog.SelectedPath
    }
    $dialog.Dispose()
})

function Test-LocationPage {
    $locError.Visible = $false
    $target = $txtTarget.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($target)) {
        $locError.Text = 'Please choose an install folder.'
        $locError.Visible = $true
        $txtTarget.Focus()
        return $false
    }
    $reason = Test-GvhInstallTargetValid -TargetPath $target -SourceRoot $srcRoot -DataDir $dataDir
    if ($reason) {
        $locError.Text = $reason
        $locError.Visible = $true
        $txtTarget.Focus()
        return $false
    }
    return $true
}

function Test-SettingsPage {
    $setError.Visible = $false
    $warn = [int]$numericBoxes['Warn'].Value
    $crit = [int]$numericBoxes['Critical'].Value
    $minFree = [int]$numericBoxes['MinFree'].Value
    $interval = [int]$numericBoxes['Interval'].Value
    $problems = @(Test-GvhSettingsValid -Warn $warn -Critical $crit -MinFree $minFree -Interval $interval)
    if ($problems.Count -gt 0) {
        Show-SettingsError -Message ($problems -join ' ') -FocusControl $numericBoxes['Warn']
        foreach ($p in $problems) {
            if ($p.Contains('critical level') -and $p.Contains('higher')) { $numericBoxes['Critical'].Focus() }
        }
        return $false
    }
    return $true
}

$btnBack.Add_Click({
    if ($script:CurrentPage -eq 'Welcome') { return }
    $idx = $pageOrder.IndexOf($script:CurrentPage)
    if ($idx -gt 0) { Show-Page $pageOrder[$idx - 1] }
})

$btnNext.Add_Click({
    switch ($script:CurrentPage) {
        'Welcome' { Show-Page 'Location' }
        'Location' { if (Test-LocationPage) { Show-Page 'Options' } }
        'Options' { Show-Page 'Settings' }
        'Settings' { if (Test-SettingsPage) { $txtReview.Lines = @(Get-ReviewSummary); Show-Page 'Review' } }
        'Review' {
            if (-not (Test-LocationPage)) { Show-Page 'Location'; return }
            if (-not (Test-SettingsPage)) { Show-Page 'Settings'; return }
            Start-InstallRun
        }
    }
})

$btnCancel.Add_Click({
    $form.Close()
})

$chkWatchdog.Add_Click({
    $numericBoxes['Interval'].Enabled = $chkWatchdog.Checked
    $infoLinks['Interval'].Enabled = $chkWatchdog.Checked
})

$btnOpenMonitor.Add_Click({
    $launcher = Join-Path $script:InstallResult.TargetDir 'Run-GpuVramHealthHidden.vbs'
    if (Test-Path -LiteralPath $launcher -PathType Leaf) {
        Start-Process -FilePath (Get-GvhWScriptPath) -ArgumentList ('//B //Nologo "' + $launcher + '"') -WindowStyle Hidden
    }
    $form.Close()
})

$btnFinishClose.Add_Click({
    $form.Close()
})

# ---------------------------------------------------------------------------
# Install execution
# ---------------------------------------------------------------------------

function Start-InstallRun {
    $script:InstallResult = $null
    $progressInstall.Style = [System.Windows.Forms.ProgressBarStyle]::Marquee
    $progressInstall.MarqueeAnimationSpeed = 60
    $txtLog.Clear()
    Show-Page 'Installing'
    [System.Windows.Forms.Application]::DoEvents()

    $onStep = {
        param($m)
        $txtLog.AppendText([string]$m + "`r`n")
        [System.Windows.Forms.Application]::DoEvents()
    }

    $script:InstallResult = Install-GvhFromSource `
        -SourceRoot $srcRoot `
        -TargetDir $txtTarget.Text.Trim() `
        -DesktopShortcut $chkDesktop.Checked `
        -StartMenu $chkStartMenu.Checked `
        -BackgroundChecks $chkWatchdog.Checked `
        -AutoStart $chkAutoStart.Checked `
        -IntervalMinutes ([int]$numericBoxes['Interval'].Value) `
        -Warn ([int]$numericBoxes['Warn'].Value) `
        -Critical ([int]$numericBoxes['Critical'].Value) `
        -MinFree ([int]$numericBoxes['MinFree'].Value) `
        -DataDir $dataDir `
        -OnStep $onStep

    if ($script:InstallResult.Success) {
        $progressInstall.Style = [System.Windows.Forms.ProgressBarStyle]::Continuous
        $progressInstall.Value = $progressInstall.Maximum
        $detail = 'You can open it now from the desktop shortcut or the Start Menu.'
        if ($script:InstallResult.IsUpgrade) { $detail = 'The existing install was upgraded in place.' + "`r`n" + $detail }
        if (-not $script:InstallResult.ConfigWritten) { $detail += "`r`nYour settings file was left untouched." }
        $finishDetail.Text = $detail
        Show-Page 'Finish'
    } else {
        $msg = [string]$script:InstallResult.Error
        if (-not [bool]$script:InstallResult.RollbackSuccess) {
            $msg += "`r`n`r`nSome changes could not be undone automatically."
            if (-not [string]::IsNullOrWhiteSpace([string]$script:InstallResult.StagingDir)) {
                $msg += "`r`nA backup folder was kept here: " + [string]$script:InstallResult.StagingDir
            }
        }
        $msg += "`r`n`r`nYou can go back and try again."
        [void][System.Windows.Forms.MessageBox]::Show($msg, 'Installation failed', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error)
        Show-Page 'Review'
    }
}

# ---------------------------------------------------------------------------
# Run
# ---------------------------------------------------------------------------

# Keep the interval row in sync with the checkbox on first display.
$numericBoxes['Interval'].Enabled = $chkWatchdog.Checked
$infoLinks['Interval'].Enabled = $chkWatchdog.Checked

Show-Page 'Welcome'
[void][System.Windows.Forms.Application]::Run($form)
$form.Dispose()
if ($null -ne $script:WizardStage -and (Test-Path -LiteralPath $script:WizardStage)) {
    Remove-Item -LiteralPath $script:WizardStage -Recurse -Force -ErrorAction SilentlyContinue
}
exit 0