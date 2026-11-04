' Runs watchdog.ps1 with no console window (used by the scheduled task).
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & dir & "\watchdog.ps1"""
CreateObject("WScript.Shell").Run cmd, 0, False
