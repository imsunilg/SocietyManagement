@echo off
rem One click on a new computer: installs what is missing, creates the database from the packaged copy and runs the application.
powershell -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0start.ps1" %*
if errorlevel 1 (
    echo.
    echo If Windows reports that the script is not digitally signed: right-click the ZIP file,
    echo choose Properties, tick Unblock, extract it again and run this file.
    pause
)
