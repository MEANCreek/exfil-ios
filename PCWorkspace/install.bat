@echo off
cd /d "%~dp0"
where py >nul 2>nul || (echo Install Python 3.11 or newer from python.org first. & pause & exit /b 1)
py -3 -m venv .venv || (pause & exit /b 1)
.venv\Scripts\python -m pip install --upgrade pip
.venv\Scripts\python -m pip install -r requirements.txt || (pause & exit /b 1)
echo.
echo Installed. Run start.bat to start PC Workspace.
pause
