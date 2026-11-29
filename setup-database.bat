@echo off
rem One click: creates only the database, from the packaged copy when there is one. Option: -ReplaceDatabase
powershell -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0start.ps1" -DatabaseOnly %*
if errorlevel 1 (
    echo.
    echo If Windows reports that the script is not digitally signed: right-click the ZIP file,
    echo choose Properties, tick Unblock, extract it again and run this file.
)
pause
