@echo off
cd /d "%~dp0"
where py >nul 2>nul
if not errorlevel 1 (
    py -3 studio\studio.py
) else (
    python studio\studio.py
)
if errorlevel 1 pause
