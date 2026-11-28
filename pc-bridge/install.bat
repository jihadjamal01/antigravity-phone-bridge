@echo off
cd /d "%~dp0"
echo Installing Antigravity Phone Bridge...
call npm install
if errorlevel 1 (
  echo Failed. Make sure Node.js is installed.
  pause
  exit /b 1
)
if not exist "remote-worker.exe" (
  if exist "%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe" (
    "%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /optimize /out:remote-worker.exe /r:System.Drawing.dll /r:System.Windows.Forms.dll RemoteWorker.cs
  ) else if exist "%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe" (
    "%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe" /nologo /optimize /out:remote-worker.exe /r:System.Drawing.dll /r:System.Windows.Forms.dll RemoteWorker.cs
  )
)
schtasks /create /tn "AntigravityPhoneBridge" /tr "wscript.exe \"%~dp0start-bridge.vbs\"" /sc ONLOGON /f >nul 2>&1
schtasks /run /tn "AntigravityPhoneBridge" >nul 2>&1
echo.
echo Bridge is running! Open the Antigravity Bridge APK on your phone (same Wi-Fi).
pause
