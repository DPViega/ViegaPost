@echo off
title VIEGA POST
rem Desbloqueia os arquivos (baixados da internet) e abre o VIEGA POST.
rem O proprio script pede permissao de administrador.
powershell -NoProfile -ExecutionPolicy Bypass -Command "Get-ChildItem -LiteralPath '%~dp0' -Recurse | Unblock-File"
start "" powershell -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0ViegaPost.ps1"
exit /b
