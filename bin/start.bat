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

if not defined RUQUERY_BIND set "RUQUERY_BIND=127.0.0.1"
if not defined RUQUERY_PORT set "RUQUERY_PORT=4567"
set "RUQUERY_URL=http://%RUQUERY_BIND%:%RUQUERY_PORT%"

echo [RuQuery] データベースのマイグレーションを確認しています...
call bundle exec rake db:migrate
if errorlevel 1 (
  echo [ERROR] マイグレーションに失敗しました。
  pause
  exit /b 1
)

echo [RuQuery] サーバーを起動します (%RUQUERY_URL%) ...
echo 終了するにはこのウィンドウで Ctrl+C を押してください。

rem サーバーが応答可能になってからブラウザを開く（最大 15 秒待機）
start "" /b powershell -NoProfile -WindowStyle Hidden -Command "for ($i = 0; $i -lt 30; $i++) { try { $r = Invoke-WebRequest -UseBasicParsing -Uri '%RUQUERY_URL%/health' -TimeoutSec 1; if ($r.StatusCode -eq 200) { break } } catch {} ; Start-Sleep -Milliseconds 500 }; Start-Process '%RUQUERY_URL%'"

call bundle exec ruby app.rb
if errorlevel 1 (
  echo [ERROR] サーバーが異常終了しました。
  pause
  exit /b 1
)
endlocal
