' Runs watchdog.ps1 with no console window (used by the scheduled task).
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
Set shell = CreateObject("WScript.Shell")
If WScript.Arguments.Count > 0 Then shell.Environment("Process")("WARP_PANEL_DATA_DIR") = WScript.Arguments(0)
cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & dir & "\watchdog.ps1"""
WScript.Quit shell.Run(cmd, 0, True)
