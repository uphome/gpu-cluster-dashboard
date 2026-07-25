@echo off
REM ============================================================
REM  GPU Cluster Dashboard - client launcher (Windows)
REM  Contents are pure ASCII on purpose: a .bat containing non-ASCII
REM  text breaks under some Windows console code pages.
REM
REM  Usage:  start.bat [config-file]      (default: config.json)
REM ============================================================
cd /d "%~dp0"

where node >nul 2>nul || (
  echo [ERROR] Node.js not found. Install it from https://nodejs.org/
  pause
  exit /b 1
)

set "CFG=%~1"
if "%CFG%"=="" set "CFG=config.json"

if not exist "%CFG%" (
  echo [ERROR] %CFG% not found.
  echo         Copy the example and edit it:  copy config.example.json config.json
  echo         Or preview with fake data:     node agent.js --demo
  pause
  exit /b 1
)

echo.
echo   Starting GPU Cluster Dashboard...
echo   Your browser will open automatically. Close THIS window to stop.
echo.
node agent.js "%CFG%"

REM Keep the window open so a startup error stays readable when double-clicked.
echo.
echo   Dashboard stopped.
pause
