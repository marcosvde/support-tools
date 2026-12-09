Set shell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
scriptPath = fso.BuildPath(fso.GetParentFolderName(WScript.ScriptFullName), "Start-dashboard.ps1")
psPath = shell.ExpandEnvironmentStrings("%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe")
If InStr(LCase(WScript.FullName), "syswow64") > 0 Then psPath = shell.ExpandEnvironmentStrings("%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe")
' Startup errors are kept in %LOCALAPPDATA%\EssilorLuxotticaSupportTools\Logs\startup-last.err.txt
dataDir = shell.ExpandEnvironmentStrings("%LOCALAPPDATA%\EssilorLuxotticaSupportTools")
logDir = dataDir & "\Logs"
On Error Resume Next
If Not fso.FolderExists(dataDir) Then fso.CreateFolder dataDir
If Not fso.FolderExists(logDir) Then fso.CreateFolder logDir
On Error GoTo 0
errFile = logDir & "\startup-last.err.txt"
cmd = "cmd.exe /d /c """"" & psPath & """ -NoProfile -STA -WindowStyle Hidden -File """ & scriptPath & """ 2>""" & errFile & """"""
shell.Environment("Process")("SUPPORTTOOLS_LAUNCHER") = "1"
started = Timer
shell.Run cmd, 0, True
' A run that ends within a minute with error output is a failed start: tell the technician where the details are.
If Timer - started < 60 And fso.FileExists(errFile) Then
    If fso.GetFile(errFile).Size > 0 Then
        MsgBox "Support Tools could not start." & vbCrLf & vbCrLf & "Details: " & errFile & vbCrLf & "Run Coletar-Logs.cmd and send the generated ZIP to support.", 16, "EssilorLuxottica Support Tools"
    End If
End If
