' MusicAutoPause launcher - runs the daemon with no console window.
' Portable: resolves its own folder, no absolute paths baked in.
' Keep this file ASCII-only: wscript reads .vbs as ANSI.
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")
scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
ps = sh.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"
cmd = """" & ps & """ -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & scriptDir & "\MusicAutoPause.ps1"""
sh.Run cmd, 0, False
