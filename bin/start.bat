@echo off
setlocal
cd /d "%~dp0.."

if defined RUQUERY_RUBY_BIN (
  set "PATH=%RUQUERY_RUBY_BIN%;%PATH%"
)

start "" http://127.0.0.1:4567
bundle exec ruby app.rb
endlocal
