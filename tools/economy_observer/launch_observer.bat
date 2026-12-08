@echo off
setlocal DisableDelayedExpansion
rem Read an existing database. This launcher never imports or generates a run.
set "GOM_OBS_DB=%~1"
if not defined GOM_OBS_DB set "GOM_OBS_DB=%GOM_OBSERVER_DB%"
if not defined GOM_OBS_DB set /p "GOM_OBS_DB=Existing observer SQLite path: "
if not defined GOM_OBS_DB goto missing_db
set "GOM_OBS_DB=%GOM_OBS_DB:"=%"
if not exist "%GOM_OBS_DB%" goto missing_db
if exist "%GOM_OBS_DB%\." goto missing_db
set "GOM_OBS_PORT=%~2"
if not defined GOM_OBS_PORT set "GOM_OBS_PORT=0"
set "GOM_OBS_PEER=%~3"
if defined GOM_OBS_PEER if not exist "%GOM_OBS_PEER%" goto missing_peer

py -3.12 -c "import sys; sys.exit(sys.version_info[:2] != (3,12))" >nul 2>&1
if not errorlevel 1 goto with_py
python -c "import sys; sys.exit(sys.version_info[:2] != (3,12))" >nul 2>&1
if errorlevel 1 goto missing_python
set "GOM_OBS_PY=python"
goto launch

:with_py
set "GOM_OBS_PY=py -3.12"

:launch
if defined GOM_OBS_PEER goto launch_compare
%GOM_OBS_PY% "%~dp0observer.py" serve "%GOM_OBS_DB%" --port "%GOM_OBS_PORT%" --open-browser
goto done

:launch_compare
%GOM_OBS_PY% "%~dp0observer.py" serve "%GOM_OBS_DB%" --compare "%GOM_OBS_PEER%" --port "%GOM_OBS_PORT%" --open-browser

:done
set "GOM_OBS_RESULT=%ERRORLEVEL%"
if "%GOM_OBS_RESULT%"=="0" exit /b 0
echo Observer could not start. Verify the database, or use port 0 to choose an available port.
pause
exit /b %GOM_OBS_RESULT%

:missing_db
echo An existing observer SQLite file is required. See README.md for initial import.
pause
exit /b 1

:missing_peer
echo The comparison database was not found.
pause
exit /b 1

:missing_python
echo Install Python 3.12 and enable py or add Python to PATH.
pause
exit /b 1
