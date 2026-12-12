@echo off
powershell -NoProfile -Command "try { (New-Object System.Net.WebClient).DownloadString('http://localhost:8734/') | Out-Null; exit 0 } catch { exit 1 }"
if %errorlevel%==0 (
  start "" "http://localhost:8734/"
  exit /b 0
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0pwa\serve.ps1" -Open
