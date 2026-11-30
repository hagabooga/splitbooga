@echo off
rem Double-click to go live on your domain (settings.env): real server + HTTPS. Close the dev window first.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0run.ps1" host
pause
