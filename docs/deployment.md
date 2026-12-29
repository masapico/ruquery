# 開発環境セットアップ・閉域環境への展開手順

RuQuery の開発環境構築、閉域（オフライン）環境持ち込み用パッケージの作成、展開・アップデート手順をまとめています。

## 1. 開発環境のセットアップ

```powershell
git clone --recurse-submodules https://github.com/masapico/ruquery.git
cd ruquery
bundle config set --local path vendor/bundle
bundle install
bundle exec rake db:migrate
bundle exec rake db:seed   # 任意：サンプルデータ投入
```

既に clone 済みの環境で `vendor/miru`（git submodule）を取得・更新する場合：

```powershell
git submodule update --init --recursive
```

### 開発時のコマンド

- **Web アプリ起動**：`bundle exec ruby app.rb`（または `bin\start.bat`）
- **テスト実行**：`bundle exec rake test`
- **FTS5 検索インデックス再構築**：`bundle exec rake search:rebuild`
- **DB マイグレーション状態確認**：`bundle exec rake db:status`
- **DB 初期化・マイグレーション再実行**：`bundle exec rake db:reset`

---

## 2. 閉域（オフライン）持ち込み用パッケージの作成

開発用 SQLite DB（`db/*.sqlite3`）・`db/uploads/`・`.git`・テスト等を除外し、アプリ本体・`vendor/bundle`・`vendor/miru`（配信対象のみ）・`.bundle/config` をまとめた ZIP を `dist/` に作成します。

```powershell
# アプリ一式のみパッケージ化（dist\ruquery-offline-YYYYMMDD.zip）
bundle exec rake package

# 展開済みの RubyInstaller 7-zip 版（x64-mingw-ucrt）も一緒に同梱する場合
$env:RUBY_DIR = "C:\tools\ruby-4.1.0-1-x64"
bundle exec rake package

# ZIP 圧縮せずフォルダのまま出力する場合
$env:NO_ZIP = "1"
bundle exec rake package
```

`bin\package.ps1` を直接実行することもできます：

```powershell
powershell -ExecutionPolicy Bypass -File bin\package.ps1 -RubyDir C:\tools\ruby-4.1.0-1-x64
```

> [!NOTE]
> ネイティブ拡張（`sqlite3` 等）の ABI を一致させるため、開発 PC と閉域 PC では同じメジャー・マイナーバージョンおよびビルド系統（例：`Ruby 4.1.0 x64-mingw-ucrt`）の RubyInstaller を使用してください。

---

## 3. 閉域 PC での展開と起動

1. 作成した ZIP を任意のローカルフォルダへ展開します。
2. Ruby をパッケージに同梱していない場合は、同一系統の RubyInstaller 7-zip 版を以下のいずれかに配置します（`bin\start.bat` / `bin\console.bat` が自動検出します）。
   - 展開フォルダ直下の `ruby\`（`.\ruby\bin\ruby.exe`）
   - 展開フォルダの 1 つ上の階層にある `ruby\`（`..\ruby\bin\ruby.exe`）
   - または環境変数 `RUQUERY_RUBY_BIN` に `ruby.exe` がある `bin` フォルダのパスを指定
3. `bin\start.bat` をダブルクリックして起動します。
   - 初回起動時に `db/app.sqlite3` の作成およびマイグレーションが自動実行されます。
   - サーバーの起動完了後、自動的にブラウザで `http://127.0.0.1:4567` が開きます。

### 主な環境変数（任意）

| 変数名 | 既定値 | 用途 |
| :--- | :--- | :--- |
| `RUQUERY_RUBY_BIN` | （未設定） | 使用する Ruby の `bin` フォルダを明示指定 |
| `RUQUERY_BIND` | `127.0.0.1` | バインドアドレス |
| `RUQUERY_PORT` | `4567` | 待ち受けポート番号 |
| `RUQUERY_DB` | `db/app.sqlite3` | SQLite DB ファイルの保存先パス |
| `RUQUERY_ASYNC_IMPORT_BYTES` | `1048576`（1 MB） | バックグラウンド非同期取り込みへ切り替えるファイルサイズしきい値（バイト、`0` で常に非同期） |
| `RUQUERY_SESSION_SECRET` | （未設定時は `db/.session_secret` に自動生成） | Cookie セッション署名用シークレット（64 バイト以上） |
| `SQL_LOG` | （未設定） | `1` を指定すると開発環境で発行 SQL を標準出力へ出力 |

---

## 4. 既存環境へのアップデート持ち込み

閉域 PC で蓄積したデータは **`db/app.sqlite3`** と **`db/uploads/`** に保存されています。

1. 起動中の RuQuery サーバーを終了します（コンソールウィンドウで `Ctrl+C`）。
2. 新しいバージョンのパッケージを別フォルダに展開します。
3. 旧フォルダから `db/app.sqlite3`（SQLite WAL モード使用のため、`-wal` / `-shm` が残っている場合はあわせて）と、存在する場合は `db/uploads/` を新フォルダの `db/` へコピーします。
4. 新フォルダの `bin\start.bat` を起動すると、差分マイグレーションが自動適用され、既存データを引き継いだまま起動します。
