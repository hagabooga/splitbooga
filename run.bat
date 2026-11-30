@echo off
rem Double-click to run splitbooga in your browser. Other modes: run app ^| server ^| test ^| export ^| check ^| reset ^| google ^| host
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0run.ps1" %*
if "%~1"=="" pause
