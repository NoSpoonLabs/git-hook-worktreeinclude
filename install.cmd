@echo off
rem git-hook-worktreeinclude: installs with the sh of Git for Windows. Start it from a command line.
rem
rem Windows searches the current folder first, so no program is named without its path here:
rem a repository may contain a git.exe or sh.exe of its own.
setlocal DisableDelayedExpansion
set "NoDefaultCurrentDirectoryInExePath=1"
call :here

set "git="
pushd "%SystemRoot%\System32" || exit /b 1
for %%G in (git.exe) do set "git=%%~$PATH:G"
popd
if not defined git goto :no_git

for %%G in ("%git%") do set "gitdir=%%~dpG"
set "sh=%gitdir%..\bin\sh.exe"
if not exist "%sh%" set "sh=%gitdir%..\..\bin\sh.exe"
if not exist "%sh%" call :ask_git
if not exist "%sh%" goto :no_sh

"%sh%" "%tool%worktreeinclude.sh" install %*
exit /b %errorlevel%

:here
rem Read in a called label: a quoted call without a path would give the current folder otherwise.
set "tool=%~dp0"
exit /b 0

:ask_git
rem A stand-in for git.exe, such as the shim of Scoop, lies outside the folder of Git: Git names its own folder.
set "execpath="
for /f "delims=" %%P in ('^""%git%" --exec-path 2^>nul^"') do set "execpath=%%P"
if defined execpath set "sh=%execpath:/=\%\..\..\..\bin\sh.exe"
exit /b 0

:no_git
echo worktreeinclude: git.exe not found on PATH 1>&2
exit /b 1

:no_sh
echo worktreeinclude: sh.exe of Git not found 1>&2
exit /b 1
