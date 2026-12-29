@echo off
setlocal
cd /d "%~dp0.."

if defined RUQUERY_RUBY_BIN (
  set "PATH=%RUQUERY_RUBY_BIN%;%PATH%"
)

bundle exec irb -I. -rconfig/environment
endlocal
