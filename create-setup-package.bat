@echo off
rem One click on this computer: puts the project and a copy of the current database into one ZIP for another computer.
powershell -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0start.ps1" -Package %*
pause
