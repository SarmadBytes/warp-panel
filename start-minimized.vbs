' Starts WARP Panel in the tray with no console window (used by "Start with Windows").
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
cmd = "powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & dir & "\WarpPanel.ps1"" -Minimized"
CreateObject("WScript.Shell").Run cmd, 0, False
