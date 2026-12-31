' Uninstall-GpuVramHealthHidden.vbs - zero-console launcher for the uninstaller
' Launches Uninstall-GpuVramHealth.ps1 with no visible console window and exits
' immediately. Follows the same pattern as Run-GpuVramHealthHidden.vbs.
Dim fso, sh, dir, ps1, cmd
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
ps1 = dir & "\Uninstall-GpuVramHealth.ps1"
cmd = sh.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File """ & ps1 & """"
sh.Run cmd, 0, False
