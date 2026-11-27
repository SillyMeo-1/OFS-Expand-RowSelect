@echo off
setlocal
set "SRC=%~dp0main.lua"
set "DEST=%APPDATA%\OFS\OFS3_data\extensions\RowSelect"
if not exist "%SRC%" (
  echo main.lua was not found next to this script.
  pause
  exit /b 1
)
if not exist "%DEST%" mkdir "%DEST%"
copy /y "%SRC%" "%DEST%\main.lua" >nul
if exist "%~dp0README.md" copy /y "%~dp0README.md" "%DEST%\README.md" >nul
echo.
echo RowSelect installed to:
echo   %DEST%
echo.
echo Next: open OpenFunscripter, go to Extensions -^> RowSelect,
echo enable it and open its window.
pause