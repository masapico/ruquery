<#
.SYNOPSIS
  閉域（オフライン）環境持ち込み用の RuQuery パッケージ（ZIP / フォルダ）を作成します。

.DESCRIPTION
  開発用 SQLite DB・テスト・.git・一時ファイルを除外し、
  アプリ本体 + vendor/bundle + vendor/miru（配信対象のみ）+ .bundle/config を
  dist/ 配下へクリーンにパッケージ化します。

.PARAMETER OutputDir
  出力先ディレクトリ（既定: dist）

.PARAMETER Name
  パッケージ名（既定: ruquery-offline-YYYYMMDD）

.PARAMETER RubyDir
  任意: 同梱したい RubyInstaller 7-zip 版フォルダのパス（中に bin\ruby.exe があるフォルダ）

.PARAMETER NoZip
  ZIP 圧縮せず、ステージングフォルダのまま出力します。

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File bin\package.ps1
  powershell -ExecutionPolicy Bypass -File bin\package.ps1 -RubyDir C:\tools\ruby-4.1.0-1-x64
#>
[CmdletBinding()]
param(
  [string]$OutputDir = "dist",
  [string]$Name = "",
  [string]$RubyDir = "",
  [switch]$NoZip
)

$ErrorActionPreference = "Stop"

$Root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
if ([string]::IsNullOrWhiteSpace($Name)) {
  $Name = "ruquery-offline-$(Get-Date -Format 'yyyyMMdd')"
}

# --- 事前チェック ---
$VendorBundle = Join-Path $Root "vendor\bundle"
$BundleConfig = Join-Path $Root ".bundle\config"
$MiruIndex    = Join-Path $Root "vendor\miru\index.html"

if (-not (Test-Path $VendorBundle)) {
  throw "vendor\bundle が見つかりません。先に 'bundle config set --local path vendor/bundle' と 'bundle install' を実行してください。"
}
if (-not (Test-Path $BundleConfig)) {
  throw ".bundle\config が見つかりません。先に 'bundle config set --local path vendor/bundle' を実行してください。"
}
if (-not (Test-Path $MiruIndex)) {
  throw "vendor\miru\index.html が見つかりません。先に 'git submodule update --init --recursive' を実行してください。"
}
if (-not [string]::IsNullOrWhiteSpace($RubyDir)) {
  $RubyExe = Join-Path $RubyDir "bin\ruby.exe"
  if (-not (Test-Path $RubyExe)) {
    throw "指定された RubyDir に bin\ruby.exe が見つかりません: $RubyDir"
  }
}

$OutRoot = if ([System.IO.Path]::IsPathRooted($OutputDir)) { $OutputDir } else { Join-Path $Root $OutputDir }
New-Item -ItemType Directory -Force -Path $OutRoot | Out-Null

$StageDir = Join-Path $OutRoot $Name
$ZipPath  = Join-Path $OutRoot "$Name.zip"

if (Test-Path $StageDir) { Remove-Item -Recurse -Force $StageDir }
if ((-not $NoZip) -and (Test-Path $ZipPath)) { Remove-Item -Force $ZipPath }
New-Item -ItemType Directory -Force -Path $StageDir | Out-Null

function Copy-RelativeItem {
  param([string]$RelPath)
  $src = Join-Path $Root $RelPath
  if (-not (Test-Path $src)) { return }
  $dst = Join-Path $StageDir $RelPath
  $parent = Split-Path -Parent $dst
  if (-not (Test-Path $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
  Copy-Item -Path $src -Destination $dst -Recurse -Force
}

Write-Host "[package] ファイルをステージング中: $StageDir"

# ルートファイル
foreach ($f in @("app.rb", "Gemfile", "Gemfile.lock", "Rakefile", "README.md", ".bundle\config")) {
  Copy-RelativeItem $f
}

# 起動バッチ
foreach ($f in @("bin\start.bat", "bin\console.bat")) {
  Copy-RelativeItem $f
}

# アプリ本体ディレクトリ
foreach ($d in @("config", "docs", "importers", "models", "public", "routes", "services", "views")) {
  Copy-RelativeItem $d
}

# DB 定義（開発用 sqlite3 や uploads は除外）
foreach ($f in @("db\migrate", "db\schema.rb", "db\seeds.rb")) {
  Copy-RelativeItem $f
}

# Bundler gem 一式（ダウンロード済み .gem キャッシュはサイズ削減のため除外）
Copy-RelativeItem "vendor\bundle"
Get-ChildItem -Path (Join-Path $StageDir "vendor\bundle") -Directory -Filter "cache" -Recurse -ErrorAction SilentlyContinue |
  Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

# Miru 本体（配信対象とライセンスのみ）
foreach ($m in @("vendor\miru\index.html", "vendor\miru\LICENSE", "vendor\miru\README.md",
                 "vendor\miru\css", "vendor\miru\js", "vendor\miru\vendor", "vendor\miru\learn")) {
  Copy-RelativeItem $m
}

# 任意: 7-zip 版 Ruby を同梱
if (-not [string]::IsNullOrWhiteSpace($RubyDir)) {
  Write-Host "[package] Ruby を同梱中: $RubyDir"
  Copy-Item -Path $RubyDir -Destination (Join-Path $StageDir "ruby") -Recurse -Force
}

$rubyVersion = (& ruby -v) 2>$null

if ($NoZip) {
  Write-Host "[package] 完了（フォルダ出力）: $StageDir"
  if ($rubyVersion) { Write-Host "[package] ビルド環境 Ruby: $rubyVersion" }
  exit 0
}

Write-Host "[package] ZIP アーカイブを作成中: $ZipPath"
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory(
  $StageDir,
  $ZipPath,
  [System.IO.Compression.CompressionLevel]::Optimal,
  $true
)

Remove-Item -Recurse -Force $StageDir

$sizeMB = [math]::Round((Get-Item $ZipPath).Length / 1MB, 2)
Write-Host "[package] 完了: $ZipPath ($sizeMB MB)"
if ($rubyVersion) { Write-Host "[package] ビルド環境 Ruby: $rubyVersion" }
if ([string]::IsNullOrWhiteSpace($RubyDir)) {
  Write-Host "[package] 備考: Ruby は未同梱です。展開先で同一系統の RubyInstaller 7-zip 版を .\ruby または ..\ruby に配置してください。"
}
