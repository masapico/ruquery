@echo off
setlocal
chcp 65001 >nul
cd /d "%~dp0.."

rem Ruby のパス解決: RUQUERY_RUBY_BIN > .\ruby\bin > ..\ruby\bin > システム PATH
if defined RUQUERY_RUBY_BIN (
  set "PATH=%RUQUERY_RUBY_BIN%;%PATH%"
) else if exist "%CD%\ruby\bin\ruby.exe" (
  set "PATH=%CD%\ruby\bin;%PATH%"
) else if exist "%CD%\..\ruby\bin\ruby.exe" (
  set "PATH=%CD%\..\ruby\bin;%PATH%"
)

where ruby >nul 2>&1
if errorlevel 1 (
  echo [ERROR] ruby.exe が見つかりません。
  echo RubyInstaller 7-zip 版を .\ruby または ..\ruby に展開するか、
  echo 環境変数 RUQUERY_RUBY_BIN に ruby.exe のある bin フォルダを指定してください。
  pause
  exit /b 1
)

call bundle exec irb -I. -rconfig/environment
endlocal
