@echo off
rem Double-click to set up and run SocietyConnect. Options: -Prod  -SetupOnly  -Test  -NoBrowser  -AutoCommit
powershell -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0start.ps1" %*
if errorlevel 1 pause
