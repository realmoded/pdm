@echo off
rem Runs the pdm.bat tests: tests\run-tests.bat [BASE_URL]
rem BASE_URL defaults to http://127.0.0.1:8099 (start tests/testserver.py first).
cscript //nologo "%~dp0run-tests.js" %*
set rc=%errorlevel%
pause
exit /b %rc%
