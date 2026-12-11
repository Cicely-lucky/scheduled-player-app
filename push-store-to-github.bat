@echo off
chcp 65001 >nul
title Push HUAWEI-STORE (小云定时听) to GitHub
cd /d "%~dp0"
setlocal enabledelayedexpansion
set GITEXE=C:\Users\jiayanli\.workbuddy\binaries\PortableGit\versions\1.2.0\cmd\git.exe
if not exist "%GITEXE%" set GITEXE=git

del push-store-log.txt 2>nul
echo [%date% %time%] script started >> push-store-log.txt

echo ==================================================
echo   Push HUAWEI-STORE branch (小云定时听) to GitHub
echo   Build triggers automatically -> download APK
echo ==================================================
echo.
echo   1. Open: https://github.com/settings/tokens/new
echo   2. Note: type  push-store
echo      Expiration: 7 days
echo   3. Check BOTH scopes:  [x] repo  and  [x] workflow
echo      (workflow required: this branch changes CI file)
echo   4. Generate token and copy it (starts with ghp_ )
echo.
set /p TOKEN=Paste your token here, then press Enter:

if "!TOKEN!"=="" (
    echo   [FAILED] No token was entered.
    pause >nul
    exit /b 1
)

"%GITEXE%" config --local credential.helper ""
"%GITEXE%" config --local core.askPass ""

set http_proxy=http://127.0.0.1:7890
set https_proxy=http://127.0.0.1:7890

echo.
echo   Pushing huawei-store (via local proxy)...
echo [%date% %time%] push attempt 1 (via proxy) >> push-store-log.txt
"%GITEXE%" -c credential.helper= push https://x-access-token:!TOKEN!@github.com/Cicely-lucky/scheduled-player-app.git huawei-store:huawei-store >> push-store-log.txt 2>&1
set RESULT=!errorlevel!
echo [%date% %time%] attempt 1 exit code: !RESULT! >> push-store-log.txt

if not "!RESULT!"=="0" (
    echo.
    echo   Proxy attempt failed, retrying without proxy...
    set http_proxy=
    set https_proxy=
    echo [%date% %time%] push attempt 2 (direct) >> push-store-log.txt
    "%GITEXE%" -c credential.helper= push https://x-access-token:!TOKEN!@github.com/Cicely-lucky/scheduled-player-app.git huawei-store:huawei-store >> push-store-log.txt 2>&1
    set RESULT=!errorlevel!
    echo [%date% %time%] attempt 2 exit code: !RESULT! >> push-store-log.txt
)

set TOKEN=

echo.
if "!RESULT!"=="0" (
    echo   [SUCCESS] huawei-store pushed! Build started.
    echo   Check status (about 5-10 min):
    echo   https://github.com/Cicely-lucky/scheduled-player-app/actions
    echo   Download APK from "Artifacts" at the bottom of the latest run.
) else (
    echo   [FAILED] Push did not complete. See push-store-log.txt
)
echo.
echo   Press any key to close this window...
pause >nul
endlocal
