@echo off
cd /d "%~dp0"
echo Installing Antigravity Phone Bridge...
call npm install
if errorlevel 1 (
  echo Failed. Make sure Node.js is installed.
  pause
  exit /b 1
)
schtasks /create /tn "AntigravityPhoneBridge" /tr "wscript.exe \"%~dp0start-bridge.vbs\"" /sc ONLOGON /f >nul 2>&1
schtasks /run /tn "AntigravityPhoneBridge" >nul 2>&1
echo.
echo Bridge is running! Open the Antigravity Bridge APK on your phone (same Wi-Fi).
pause
