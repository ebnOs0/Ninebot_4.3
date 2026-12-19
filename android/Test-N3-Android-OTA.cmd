@echo off
cd /d "%~dp0Ninebot_4.3_Android"
pwsh -NoProfile -File ".\Verify-OTA.ps1"
if errorlevel 1 (echo OTA OFFLINE CHECK FAILED) else (echo OTA OFFLINE CHECK PASSED - NOT VEHICLE APPROVAL)
pause
