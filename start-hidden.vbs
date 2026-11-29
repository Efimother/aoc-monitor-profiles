' Запускает трей-приложение «Профили монитора» без мигания консоли.
' С любым аргументом (ярлык на рабочем столе) — сразу открывает окно настроек.
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
extra = ""
If WScript.Arguments.Count > 0 Then extra = " -ShowEditor"
CreateObject("WScript.Shell").Run "powershell.exe -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File """ & dir & "\MonitorProfiles.ps1""" & extra, 0, False
