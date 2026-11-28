@echo off
setlocal
cd /d "%~dp0"
title GameBoost - Game Network Assistant
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0GameBoost.ps1" %*
if errorlevel 1 (
  echo.
  echo [GameBoost] exited with error. Press any key to close.
  pause >nul
)
endlocal
