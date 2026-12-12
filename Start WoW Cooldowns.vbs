Set shell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
folder = fso.GetParentFolderName(WScript.ScriptFullName)
scriptPath = folder & "\app.ps1"
ps = shell.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"
extra = ""
If WScript.Arguments.Count > 0 Then
  If LCase(WScript.Arguments(0)) = "background" Then
    extra = " -Background"
  End If
End If
q = Chr(34)
command = q & ps & q & " -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File " & q & scriptPath & q & extra
shell.Run command, 0, False
