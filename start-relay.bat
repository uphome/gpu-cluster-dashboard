@echo off
REM ============================================================
REM  GPU Cluster Dashboard - RELAY launcher (Windows, needs admin)
REM
REM  Run this ONLY on the always-on relay machine that sits inside the
REM  cluster's network. It needs Administrator because toggling the port
REM  proxy uses netsh. Contents are pure ASCII on purpose.
REM
REM  Usage:  start-relay.bat [config-file]   (default: config.relay.json)
REM ============================================================
net session >nul 2>&1
if not "%errorlevel%"=="0" (
  echo Requesting administrator privileges...
  REM Start-Process rejects an empty -ArgumentList, so branch on whether one was given.
  if "%~1"=="" (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  ) else (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -ArgumentList '%~1' -Verb RunAs"
  )
  exit /b
)
cd /d "%~dp0"

where node >nul 2>nul || (
  echo [ERROR] Node.js not found. Install it from https://nodejs.org/
  pause
  exit /b 1
)

set "CFG=%~1"
if "%CFG%"=="" set "CFG=config.relay.json"

if not exist "%CFG%" (
  echo [ERROR] %CFG% not found.
  echo         Copy the example and edit it:  copy config.relay.example.json config.relay.json
  echo         The apiToken MUST match the one in the client's config.json.
  pause
  exit /b 1
)

REM Read the API port out of the config instead of hardcoding it.
set "PORT="
for /f "usebackq delims=" %%p in (`node -e "console.log(JSON.parse(require('fs').readFileSync(process.argv[1],'utf8')).port||8722)" "%CFG%"`) do set "PORT=%%p"
if "%PORT%"=="" set "PORT=8722"

REM Firewall: allow the dashboard API inbound ONLY from the Tailscale CGNAT range.
REM Without remoteip= this port would be reachable from every network the machine
REM is attached to, which for a campus/office LAN means everyone.
netsh advfirewall firewall delete rule name="GpuClusterDashboard API %PORT%" >nul 2>&1
netsh advfirewall firewall add rule name="GpuClusterDashboard API %PORT%" dir=in action=allow protocol=TCP localport=%PORT% remoteip=100.64.0.0/10 >nul
echo Firewall: API port %PORT% allowed from Tailscale (100.64.0.0/10) only.

echo.
echo   Starting RELAY dashboard (admin, %CFG%)...
echo   Your browser will open automatically. Close THIS window to stop.
echo.
echo   NOTE: port forwarding is a persistent Windows setting. Closing this
echo         window does NOT turn it off. To turn it off later, run:
echo             node agent.js %CFG% --forward off
echo.
node agent.js "%CFG%"

echo.
echo   Dashboard stopped. Port forwarding (if enabled) is still active.
pause
