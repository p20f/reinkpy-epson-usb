@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Run-ReInkPy.ps1" %*
set "REINKPY_RESULT=%ERRORLEVEL%"
echo.
set /p "REINKPY_CLOSE=Press Enter to close this window. "
exit /b %REINKPY_RESULT%
