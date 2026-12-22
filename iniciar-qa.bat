@echo off
cd /d "%~dp0"
echo Abre http://127.0.0.1:5500/registro-qa.html en Chrome.
echo Para cerrar el servidor presiona Ctrl+C.
where py >nul 2>nul
if %errorlevel%==0 (
  py -3 -m http.server 5500 --bind 127.0.0.1
) else (
  where python >nul 2>nul
  if errorlevel 1 (
    echo No se encontro Python. Instala Python 3 o usa Live Server en el puerto 5500.
    pause
    exit /b 1
  )
  python -m http.server 5500 --bind 127.0.0.1
)
pause
