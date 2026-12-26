@echo off
rem Start the PC Commander agent on the PC.
cd /d "%~dp0"
where python >nul 2>nul
if %errorlevel%==0 (
    python pc_commander_server.py
    goto :end
)
where py >nul 2>nul
if %errorlevel%==0 (
    py pc_commander_server.py
    goto :end
)
echo.
echo Python was not found. Install it with:
echo     winget install Python.Python.3.12
echo then close this window and start the agent again.
echo.
:end
echo.
pause
