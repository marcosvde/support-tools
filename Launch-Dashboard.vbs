Set shell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
scriptPath = fso.BuildPath(fso.GetParentFolderName(WScript.ScriptFullName), "Start-dashboard.ps1")
psPath = shell.ExpandEnvironmentStrings("%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe")
If InStr(LCase(WScript.FullName), "syswow64") > 0 Then psPath = shell.ExpandEnvironmentStrings("%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe")
shell.Run """" & psPath & """ -NoProfile -STA -WindowStyle Hidden -File """ & scriptPath & """", 0, False