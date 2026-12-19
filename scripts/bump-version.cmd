@echo off
rem Starts bump-version.sh with the sh of Git for Windows.
setlocal DisableDelayedExpansion

set "git="
for %%G in (git.exe) do set "git=%%~$PATH:G"
if not defined git goto :no_git

for %%G in ("%git%") do set "gitdir=%%~dpG"
set "sh=%gitdir%..\bin\sh.exe"
if not exist "%sh%" set "sh=%gitdir%..\..\bin\sh.exe"
if not exist "%sh%" call :ask_git
if not exist "%sh%" goto :no_sh

"%sh%" "%~dp0bump-version.sh" %*
exit /b %errorlevel%

:ask_git
rem A stand-in for git.exe, such as the shim of Scoop, lies outside the folder of Git: Git names its own folder.
set "execpath="
for /f "delims=" %%P in ('^""%git%" --exec-path 2^>nul^"') do set "execpath=%%P"
if defined execpath set "sh=%execpath:/=\%\..\..\..\bin\sh.exe"
exit /b 0

:no_git
echo bump-version: git.exe not found on PATH 1>&2
exit /b 1

:no_sh
echo bump-version: sh.exe of Git not found 1>&2
exit /b 1
