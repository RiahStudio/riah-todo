@echo off
setlocal
cd /d "%~dp0"
set "PATH=%ProgramFiles%\nodejs;%LocalAppData%\Programs\node;C:\nvm4w\nodejs;%PATH%"
node server.mjs
exit /b %errorlevel%
