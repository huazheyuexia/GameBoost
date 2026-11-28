@echo off
setlocal
cd /d "%~dp0"
title GameBoost - Boost one game
echo Usage: drag a game EXE onto this file, or run:
echo   powershell -NoProfile -ExecutionPolicy Bypass -File "Boost-Game.ps1" -Exe "D:\Games\Game\game.exe" -Affinity -Clean -Keep
echo.
if "%~1"=="" (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Boost-Game.ps1"
) else (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Boost-Game.ps1" -Exe "%~1" -Affinity -Clean -Fps
)
endlocal
