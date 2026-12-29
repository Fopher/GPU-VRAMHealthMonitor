# SettingsDialog.ps1 - dark WinForms settings editor for GPU-VRAM Health Monitor.
# Compatible with Windows PowerShell 5.1 and PowerShell 7+. Pure ASCII.

function Show-GvhSettingsDialog {
    param(
        [Parameter(Mandatory = $true)]$Config,
        [Parameter(Mandatory = $true)][string]$ConfigPath
    )

    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing

    $bgForm = [System.Drawing.Color]::FromArgb(24, 27, 33)
    $bgInput = [System.Drawing.Color]::FromArgb(31, 36, 44)
    $fgMain = [System.Drawing.Color]::FromArgb(240, 243, 248)
    $fgMuted = [System.Drawing.Color]::FromArgb(148, 163, 184)
    $colPrimary = [System.Drawing.Color]::FromArgb(37, 99, 235)
    $colNeutral = [System.Drawing.Color]::FromArgb(46, 52, 64)

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = 'Settings - GPU-VRAM Health Monitor'
    $dlg.Size = New-Object System.Drawing.Size(560, 540)
    $dlg.StartPosition = 'CenterParent'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MinimizeBox = $false
    $dlg.MaximizeBox = $false
    $dlg.BackColor = $bgForm
    $dlg.ForeColor = $fgMain
    $dlg.Font = New-Object System.Drawing.Font('Segoe UI', 9.0)

    function New-SettingLabel {
        param([string]$Text, [int]$X, [int]$Y, [int]$W = 210)
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $Text
        $l.Location = New-Object System.Drawing.Point($X, $Y)
        $l.Size = New-Object System.Drawing.Size($W, 20)
        $l.ForeColor = $fgMain
        return $l
    }

    function New-NumericBox {
        param([int]$Val, [int]$Min, [int]$Max, [int]$X, [int]$Y, [int]$W = 86)
        $n = New-Object System.Windows.Forms.NumericUpDown
        $n.Location = New-Object System.Drawing.Point($X, $Y)
        $n.Size = New-Object System.Drawing.Size($W, 24)
        $n.Minimum = $Min
        $n.Maximum = $Max
        $n.Value = [math]::Min($Max, [math]::Max($Min, $Val))
        $n.BackColor = $bgInput
        $n.ForeColor = $fgMain
        return $n
    }

    function New-DarkTextBox {
        param([string]$Text, [int]$X, [int]$Y, [int]$W, [int]$H = 24, [bool]$MultiLine = $false)
        $t = New-Object System.Windows.Forms.TextBox
        $t.Location = New-Object System.Drawing.Point($X, $Y)
        $t.Size = New-Object System.Drawing.Size($W, $H)
        $t.BackColor = $bgInput
        $t.ForeColor = $fgMain
        $t.BorderStyle = 'FixedSingle'
        $t.Multiline = $MultiLine
        if ($MultiLine) {
            $t.ScrollBars = 'Vertical'
            $t.AcceptsReturn = $true
        }
        $t.Text = $Text
        return $t
    }

    function New-DlgButton {
        param([string]$Text, [int]$X, [int]$Y, [int]$W, [System.Drawing.Color]$Bg)
        $b = New-Object System.Windows.Forms.Button
        $b.Text = $Text
        $b.Location = New-Object System.Drawing.Point($X, $Y)
        $b.Size = New-Object System.Drawing.Size($W, 32)
        $b.FlatStyle = 'Flat'
        $b.BackColor = $Bg
        $b.ForeColor = [System.Drawing.Color]::White
        $b.FlatAppearance.BorderSize = 0
        return $b
    }

    $dlg.Controls.Add((New-SettingLabel 'Warning Threshold (%)' 18 18 165))
    $numWarn = New-NumericBox -Val $Config.warnUsedPercent -Min 10 -Max 99 -X 188 -Y 15 -W 74
    $dlg.Controls.Add($numWarn)

    $dlg.Controls.Add((New-SettingLabel 'Critical Threshold (%)' 286 18 165))
    $numCrit = New-NumericBox -Val $Config.criticalUsedPercent -Min 10 -Max 100 -X 454 -Y 15 -W 74
    $dlg.Controls.Add($numCrit)

    $dlg.Controls.Add((New-SettingLabel 'Min Free Warning (MiB)' 18 52 165))
    $numMinFree = New-NumericBox -Val $Config.minFreeMiBWarning -Min 0 -Max 65536 -X 188 -Y 49 -W 74
    $dlg.Controls.Add($numMinFree)

    $dlg.Controls.Add((New-SettingLabel 'Alert Cooldown (min)' 286 52 165))
    $numCooldown = New-NumericBox -Val $Config.watchdogCooldownMinutes -Min 1 -Max 1440 -X 454 -Y 49 -W 74
    $dlg.Controls.Add($numCooldown)

    $dlg.Controls.Add((New-SettingLabel 'Auto-Refresh Interval (s)' 18 86 165))
    $numRefresh = New-NumericBox -Val $Config.refreshIntervalSeconds -Min 1 -Max 60 -X 188 -Y 83 -W 74
    $dlg.Controls.Add($numRefresh)

    $dlg.Controls.Add((New-SettingLabel 'GPU Index (default 0)' 286 86 165))
    $numGpu = New-NumericBox -Val $Config.gpuIndex -Min 0 -Max 15 -X 454 -Y 83 -W 74
    $dlg.Controls.Add($numGpu)

    $chkPaused = New-Object System.Windows.Forms.CheckBox
    $chkPaused.Text = 'Pause background watchdog alerts'
    $chkPaused.Location = New-Object System.Drawing.Point(18, 120)
    $chkPaused.Size = New-Object System.Drawing.Size(320, 22)
    $chkPaused.ForeColor = $fgMain
    $chkPaused.Checked = [bool]$Config.alertsPaused
    $dlg.Controls.Add($chkPaused)

    $dlg.Controls.Add((New-SettingLabel 'Protected System Processes (comma-separated, never closed)' 18 152 510))
    $txtProtected = New-DarkTextBox -Text (@($Config.protectedProcesses) -join ', ') -X 18 -Y 174 -W 510 -H 42 -MultiLine $true
    $dlg.Controls.Add($txtProtected)

    $dlg.Controls.Add((New-SettingLabel 'Protected AI Processes (comma-separated, tagged and never auto-closed)' 18 224 510))
    $txtAi = New-DarkTextBox -Text (@($Config.aiProcesses) -join ', ') -X 18 -Y 246 -W 510 -H 28 -MultiLine $false
    $dlg.Controls.Add($txtAi)

    $dlg.Controls.Add((New-SettingLabel 'Quiet Apps (comma-separated, suppress alerts while running, e.g. games)' 18 282 510))
    $txtQuiet = New-DarkTextBox -Text (@($Config.quietApps) -join ', ') -X 18 -Y 304 -W 510 -H 28 -MultiLine $false
    $dlg.Controls.Add($txtQuiet)

    $dlg.Controls.Add((New-SettingLabel 'Optional Auto-Reset Rules (one per line: processName=thresholdMiB, empty by default)' 18 340 510))
    $ruleLines = @($Config.autoResetRules | ForEach-Object { ('{0}={1}' -f $_.processName, $_.thresholdMiB) })
    $txtRules = New-DarkTextBox -Text ($ruleLines -join "`r`n") -X 18 -Y 362 -W 510 -H 68 -MultiLine $true
    $dlg.Controls.Add($txtRules)

    $lblNote = New-Object System.Windows.Forms.Label
    $lblNote.Text = 'Config file: ' + $ConfigPath
    $lblNote.Location = New-Object System.Drawing.Point(18, 434)
    $lblNote.Size = New-Object System.Drawing.Size(510, 18)
    $lblNote.ForeColor = $fgMuted
    $lblNote.Font = New-Object System.Drawing.Font('Segoe UI', 8.0)
    $dlg.Controls.Add($lblNote)

    $btnSave = New-DlgButton -Text 'Save' -X 18 -Y 460 -W 92 -Bg $colPrimary
    $btnReset = New-DlgButton -Text 'Reset Defaults' -X 118 -Y 460 -W 116 -Bg $colNeutral
    $btnOpen = New-DlgButton -Text 'Open Config File' -X 242 -Y 460 -W 128 -Bg $colNeutral
    $btnCancel = New-DlgButton -Text 'Cancel' -X 436 -Y 460 -W 92 -Bg $colNeutral
    $dlg.Controls.AddRange(@($btnSave, $btnReset, $btnOpen, $btnCancel))

    $script:DialogResultConfig = $null

    $btnReset.Add_Click({
        $def = Get-GvhDefaultConfig
        $numWarn.Value = $def.warnUsedPercent
        $numCrit.Value = $def.criticalUsedPercent
        $numMinFree.Value = $def.minFreeMiBWarning
        $numCooldown.Value = $def.watchdogCooldownMinutes
        $numRefresh.Value = $def.refreshIntervalSeconds
        $numGpu.Value = $def.gpuIndex
        $chkPaused.Checked = [bool]$def.alertsPaused
        $txtProtected.Text = (@($def.protectedProcesses) -join ', ')
        $txtAi.Text = (@($def.aiProcesses) -join ', ')
        $txtQuiet.Text = ''
        $txtRules.Text = ''
    })

    $btnOpen.Add_Click({
        if (-not (Test-Path -LiteralPath $ConfigPath)) {
            try { [void](Save-GvhConfig -Config $Config -ConfigPath $ConfigPath) } catch { }
        }
        if (Test-Path -LiteralPath $ConfigPath) {
            Start-Process 'notepad.exe' -ArgumentList ('"' + $ConfigPath + '"') | Out-Null
        }
    })

    $btnCancel.Add_Click({
        $dlg.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
        $dlg.Close()
    })

    $btnSave.Add_Click({
        $warnVal = [int]$numWarn.Value
        $critVal = [int]$numCrit.Value
        if ($critVal -lt $warnVal) {
            [System.Windows.Forms.MessageBox]::Show(
                'Critical Threshold (%) must be greater than or equal to Warning Threshold (%).',
                'Invalid Thresholds', 'OK', 'Warning'
            ) | Out-Null
            return
        }

        $protList = ConvertTo-GvhStringList $txtProtected.Text
        $aiList = ConvertTo-GvhStringList $txtAi.Text
        $quietList = ConvertTo-GvhStringList $txtQuiet.Text

        $blockedSet = @{}
        foreach ($p in $protList) { $blockedSet[$p] = $true }
        foreach ($a in $aiList) { $blockedSet[$a] = $true }

        $parsedRules = @()
        foreach ($rawLine in ($txtRules.Text -split '\r?\n')) {
            $line = $rawLine.Trim()
            if ($line.Length -eq 0) { continue }
            if ($line -notmatch '^([^=]+)=(\d+)$') {
                [System.Windows.Forms.MessageBox]::Show(
                    ("Invalid auto-reset rule: '{0}'. Use format: processName=thresholdMiB" -f $line),
                    'Invalid Auto-Reset Rule', 'OK', 'Warning'
                ) | Out-Null
                return
            }
            $rName = Normalize-GvhProcessName $Matches[1]
            $rThresh = [int]$Matches[2]
            if ([string]::IsNullOrEmpty($rName)) {
                [System.Windows.Forms.MessageBox]::Show('Auto-reset process name cannot be empty.', 'Invalid Auto-Reset Rule', 'OK', 'Warning') | Out-Null
                return
            }
            if ($blockedSet.ContainsKey($rName)) {
                [System.Windows.Forms.MessageBox]::Show(
                    ("'{0}' is listed as a protected or AI process and cannot be added to auto-reset rules." -f $rName),
                    'Protected Process', 'OK', 'Warning'
                ) | Out-Null
                return
            }
            if ($rThresh -lt 256) {
                [System.Windows.Forms.MessageBox]::Show(
                    ("Auto-reset threshold for '{0}' must be at least 256 MiB." -f $rName),
                    'Invalid Threshold', 'OK', 'Warning'
                ) | Out-Null
                return
            }
            $parsedRules += [PSCustomObject]@{
                processName = $rName
                thresholdMiB = $rThresh
            }
        }

        $candidate = [PSCustomObject]@{
            gpuIndex = [int]$numGpu.Value
            warnUsedPercent = $warnVal
            criticalUsedPercent = $critVal
            minFreeMiBWarning = [int]$numMinFree.Value
            minProcessDisplayMiB = $Config.minProcessDisplayMiB
            refreshIntervalSeconds = [int]$numRefresh.Value
            watchdogCooldownMinutes = [int]$numCooldown.Value
            alertsPaused = [bool]$chkPaused.Checked
            protectedProcesses = $protList
            aiProcesses = $aiList
            quietApps = $quietList
            autoResetRules = $parsedRules
        }
        try {
            $script:DialogResultConfig = Save-GvhConfig -Config $candidate -ConfigPath $ConfigPath
            $dlg.DialogResult = [System.Windows.Forms.DialogResult]::OK
            $dlg.Close()
        } catch {
            [System.Windows.Forms.MessageBox]::Show(
                ('Failed to save settings: ' + $_.Exception.Message),
                'Save Error', 'OK', 'Error'
            ) | Out-Null
        }
    })

    $dlg.CancelButton = $btnCancel
    try {
        [void]$dlg.ShowDialog()
    } finally {
        $dlg.Dispose()
    }
    return $script:DialogResultConfig
}
