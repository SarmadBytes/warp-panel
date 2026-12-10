' Starts WARP Panel in the tray with no console window (used by "Start with Windows").
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
Set shell = CreateObject("WScript.Shell")
If WScript.Arguments.Count > 0 Then shell.Environment("Process")("WARP_PANEL_DATA_DIR") = WScript.Arguments(0)
cmd = "powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & dir & "\WarpPanel.ps1"" -Minimized"
shell.Run cmd, 0, False
