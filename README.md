# RuQuery

Windows 11（RubyInstaller 7-zip 版・オフライン完結）で動作する、ActiveRecord ファーストのローカル業務データハブです。

- **構造化データの蓄積・分析**：CSV（UTF-8 / Shift_JIS）・Excel（`.xlsx`）を SQLite に取り込み、ダッシュボード・時系列エクスプローラー・明細検索・IRB コンソールから ActiveRecord モデルで扱えます。
- **Miru 統合 BI（`/miru/`）**：[`masapico/miru`](https://github.com/masapico/miru) を `vendor/miru`（git submodule）として同梱。Miru 本体は無改造のまま、`/miru/` 経由で RuQuery のデータを直接読み込み、吹き出しコメント付きスナップショット（`.miru.json`）を DB 保存し、「保存時点の再現」と「最新データでのその後の変化」をワンクリックで切り替えられます。
- **非構造化資料・FTS5 横断検索**：PDF / Excel / テキストの本文抽出や手書きメモを蓄積し、SQLite FTS5 で数値・グラフ・資料・タスク・ログを横断検索できます。
- **根拠紐づけ・プロジェクト・軽量 GTD**：グラフ上の変化点と根拠資料を紐づけ、プロジェクト単位で資料・グラフ・タスクを整理できます。
- **ログ解析**：フォーマット定義・リアルタイムプレビュー付きでログを取り込み、時間帯別集計や検索ができます。

## セットアップ（開発環境）

```powershell
git clone --recurse-submodules https://github.com/masapico/ruquery.git
cd ruquery
bundle config set --local path vendor/bundle
bundle install
bundle exec rake db:migrate
bundle exec rake db:seed   # 任意：サンプルデータ投入
```

既に clone 済みの環境で `vendor/miru` を取得・更新する場合：

```powershell
git submodule update --init --recursive
```

## 起動方法

- **Web アプリ**：`bin\start.bat`（未適用マイグレーションを自動実行し、`http://127.0.0.1:4567` を開きます）
  - 手動起動：`bundle exec ruby app.rb`
- **IRB コンソール**：`bin\console.bat`（ActiveRecord モデル群がロード済み）
- **テスト実行**：`bundle exec rake test`

## 主な画面

| パス | 機能 |
| :--- | :--- |
| `/` | カスタマイズ可能なダッシュボード（ウィジェット配置） |
| `/topics` | プロジェクト管理（まとめメモ・関連タスク・グラフ・資料の集約） |
| `/tasks` | 軽量 GTD タスク管理（Inbox / Next / Waiting / Someday / Done） |
| `/documents` | 資料・メモ管理（PDF / Excel / テキスト本文抽出・手書きメモ） |
| `/explorer` | 時系列エクスプローラー（粒度切替・移動平均・前年同期比較・ズーム/パン・ドリルダウン） |
| `/records` | データ検索・CSV / Excel エクスポート・「Miru で分析」起動 |
| `/logs` | ログ解析・取り込み（フォーマット定義・リアルタイムプレビュー・集計・検索） |
| `/snapshots` | 保存済み Miru スナップショット一覧（コメント検索・保存時点／最新データ切替・根拠資料紐づけ） |
| `/imports` | CSV / Excel アップロード取り込み・SHA256 二重取り込み防止・バッチ単位削除 |
| `/miru/` | RuQuery 連携モードの Miru（データセット直接読込・DB 保存・最新データ追従・関連資料パネル） |
| `/search` | SQLite FTS5 横断検索（資料・グラフ・データ・タスク・ログ） |

## 閉域（オフライン）環境への持ち込み・展開手順

### 1. 持ち込み用 ZIP パッケージの作成（開発 PC）

開発用 DB（`db/*.sqlite3`）や `.git`・テストを除き、アプリ本体・`vendor/bundle`・`vendor/miru`・`.bundle/config` をまとめた ZIP を `dist/` に作成します。

```powershell
# アプリ一式のみパッケージ化
bundle exec rake package

# 展開済みの RubyInstaller 7-zip 版（x64-mingw-ucrt）も一緒に同梱する場合
$env:RUBY_DIR = "C:\tools\ruby-4.1.0-1-x64"
bundle exec rake package
```

> [!NOTE]
> ネイティブ拡張（`sqlite3` 等）の ABI を一致させるため、開発 PC と閉域 PC は同じメジャー・マイナーバージョンおよびビルド系統（例：`Ruby 4.1.0 x64-mingw-ucrt`）の RubyInstaller を使用してください。

### 2. 閉域 PC での展開と起動

1. 作成した ZIP を展開します。
2. Ruby を同梱していない場合は、同一系統の RubyInstaller 7-zip 版を以下のいずれかに配置します（`bin\start.bat` が自動検出します）。
   - 展開フォルダ直下の `ruby\`（`ruquery-offline-...\ruby\bin\ruby.exe`）
   - 展開フォルダの 1 つ上の階層にある `ruby\`（`..\ruby\bin\ruby.exe`）
   - または環境変数 `RUQUERY_RUBY_BIN` に `ruby.exe` がある `bin` フォルダを指定
3. `bin\start.bat` をダブルクリックして起動します（初回起動時に自動で `db/app.sqlite3` の作成・マイグレーションが行われ、サーバー起動後にブラウザが開きます）。

### 3. 既存環境へのアップデート持ち込み

閉域 PC で蓄積したデータは **`db/app.sqlite3`** と **`db/uploads/`** に保存されています。
新しいパッケージへ更新する際は、旧フォルダから `db/app.sqlite3`（およびあれば `db/uploads/`）を新フォルダの `db/` へコピーしてから `bin\start.bat` を起動すると、差分マイグレーションが自動適用されてデータを引き継げます。
