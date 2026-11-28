@echo off
setlocal
cd /d "%~dp0"
title FpsBoost - Raise FPS
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0FpsBoost.ps1" %*
if errorlevel 1 (
  echo.
  echo [FpsBoost] exited with error. Press any key to close.
  pause >nul
)
endlocal
