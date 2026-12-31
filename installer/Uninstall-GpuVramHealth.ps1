# Uninstall-GpuVramHealth.ps1 - dark WinForms confirmation dialog for the uninstaller.
#
# Double-click entry point is the installed hidden launcher
# (installer\Uninstall-GpuVramHealthHidden.vbs). Runs on the built-in Windows
# PowerShell 5.1 only. Reads the install manifest, asks for confirmation, then
# removes the background check task and every shortcut FIRST (so the 5-minute
# task cannot fire mid-deletion), aborts with a plain message while the monitor
# GUI is still running, and only then deletes the install folder from a temp
# staging copy. Settings and logs are kept unless the user ticks the delete box.
# Pure ASCII. Zero external dependencies.

# ---- Launch-path guard: the uninstaller requires Windows PowerShell 5.1 ----
if ($PSVersionTable.PSVersion.Major -ne 5) {
    Add-Type -AssemblyName System.Windows.Forms
    [void][System.Windows.Forms.MessageBox]::Show(
        'The uninstaller must run with Windows PowerShell 5.1. Double-click the uninstall launcher.',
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

# Dark palette, duplicated from src\SettingsDialog.ps1 style reference.
$script:BgForm = [System.Drawing.Color]::FromArgb(24, 27, 33)
$script:BgPanel = [System.Drawing.Color]::FromArgb(28, 32, 40)
$script:FgMain = [System.Drawing.Color]::FromArgb(240, 243, 248)
$script:ColPrimary = [System.Drawing.Color]::FromArgb(37, 99, 235)
$script:ColNeutral = [System.Drawing.Color]::FromArgb(46, 52, 64)
$script:ColError = [System.Drawing.Color]::FromArgb(248, 113, 113)

# ---------------------------------------------------------------------------
# Manifest trust gate: nothing is removed unless the record is verifiable.
# ---------------------------------------------------------------------------

$dataDir = Get-GvhDefaultDataDir
$manifestPath = Get-GvhManifestPath -DataDir $dataDir
$manifest = Read-GvhInstallManifest -ManifestPath $manifestPath
$trust = Test-GvhManifestTrusted `
    -Manifest $manifest `
    -SourceRoot (Get-GvhNormalizedPath $PSScriptRoot) `
    -DataDir $dataDir `
    -SkipSourceConflict

if (-not $trust.Trusted) {
    [void][System.Windows.Forms.MessageBox]::Show(
        ('Nothing was removed. The uninstaller could not verify the install record. ' + [string]$trust.Reason),
        'GPU-VRAM Health Monitor',
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Warning)
    exit 1
}
$installDir = $trust.InstallDir

# ---------------------------------------------------------------------------
# Confirmation dialog
# ---------------------------------------------------------------------------

$form = New-Object System.Windows.Forms.Form
$form.Text = 'Uninstall GPU-VRAM Health Monitor'
$form.Size = New-Object System.Drawing.Size(560, 400)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.MinimizeBox = $false
$form.BackColor = $script:BgForm
$form.ForeColor = $script:FgMain
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9.0)

function New-UniLabel {
    param([string]$Text, [int]$X, [int]$Y, [int]$W = 512, [int]$H = 20, [bool]$Bold = $false, [double]$Size = 9.0)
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

function New-UniButton {
    param([string]$Text, [int]$X, [int]$Y, [int]$W = 110, [object]$Bg = $null)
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

[void]$form.Controls.Add((New-UniLabel 'Uninstall GPU-VRAM Health Monitor' 24 20 512 28 $true 13))
[void]$form.Controls.Add((New-UniLabel 'This removes the monitor from your user account.' 24 56 512 20))

$listPanel = New-Object System.Windows.Forms.Panel
$listPanel.Location = New-Object System.Drawing.Point(24, 88)
$listPanel.Size = New-Object System.Drawing.Size(512, 168)
$listPanel.BackColor = $script:BgPanel
[void]$form.Controls.Add($listPanel)
$removedLines = @(Get-GvhUninstallRemovedLines -InstallDir $installDir)
[void]$listPanel.Controls.Add((New-UniLabel (($removedLines | ForEach-Object { '- ' + $_ }) -join "`r`n") 14 12 484 144))

$chkDelete = New-Object System.Windows.Forms.CheckBox
$chkDelete.Text = 'Delete my settings and logs too (kept by default)'
$chkDelete.Location = New-Object System.Drawing.Point(24, 268)
$chkDelete.Size = New-Object System.Drawing.Size(512, 24)
$chkDelete.ForeColor = $script:FgMain
$chkDelete.Checked = $false
[void]$form.Controls.Add($chkDelete)

$btnUninstall = New-UniButton 'Uninstall' 312 312 110 $script:ColPrimary
$btnCancel = New-UniButton 'Cancel' 426 312 110
[void]$form.Controls.Add($btnUninstall)
[void]$form.Controls.Add($btnCancel)
# Esc cancels the dialog, matching the CancelButton wiring in src\SettingsDialog.ps1.
$form.CancelButton = $btnCancel

$script:Confirmed = $false
$btnUninstall.Add_Click({
    $script:Confirmed = $true
    $form.Close()
})
$btnCancel.Add_Click({
    $form.Close()
})

# The removal engine (Invoke-GvhUninstallRun) lives in InstallerCore.ps1, which is
# dot-sourced above, so the same GUI-free logic can be unit-tested and reused.

# ---------------------------------------------------------------------------
# Run
# ---------------------------------------------------------------------------

[void][System.Windows.Forms.Application]::Run($form)

if (-not $script:Confirmed) { exit 0 }

$result = Invoke-GvhUninstallRun -InstallDir $installDir -ManifestPath $manifestPath -DataDir $dataDir -SelfPath $PSCommandPath -DeleteSettings $chkDelete.Checked

if ($result.GuiRunning) {
    [void][System.Windows.Forms.MessageBox]::Show(
        ('The monitor is still running, so the install folder was not deleted. The background task and shortcuts were already removed; close the monitor from the system tray and run the uninstaller again to finish.'),
        'GPU-VRAM Health Monitor',
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Information)
    exit 1
}

if ($result.Success) {
    $detail = 'Removed: ' + (($result.Removed) -join ', ') + '.'
    if ($chkDelete.Checked) {
        $detail += ' Settings and logs were deleted.'
    } else {
        $detail += ' Your settings and logs were kept.'
    }
    [void][System.Windows.Forms.MessageBox]::Show($detail, 'GPU-VRAM Health Monitor', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information)
    exit 0
}

$msg = 'The uninstall did not finish completely.'
if ($result.Failed.Count -gt 0) { $msg += "`r`nProblems: " + (($result.Failed) -join '; ') }
if ($result.Remaining.Count -gt 0) { $msg += "`r`nStill on disk: " + (($result.Remaining) -join '; ') }
$msg += "`r`nThe install record was kept so you can run the uninstaller again."
[void][System.Windows.Forms.MessageBox]::Show($msg, 'GPU-VRAM Health Monitor', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error)
exit 1
