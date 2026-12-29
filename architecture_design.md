# ローカル業務データハブ 設計ドキュメント

日常的に Ruby に触れる楽しさを取り戻しつつ、職場の Windows 11 環境（RubyInstaller 7-zip 版・オフライン完結）で実用的に使える個人用データ基盤の設計案です。

**Phase 1（CSV/Excel の定期データ蓄積＆ダッシュボード）**から小さく始め、共通の取り込み基盤とモジュール構造によって **Phase 2（ログ解析＆検索）**、**Phase 3（PDF/Excel 資料の横断検索）**へ無理なく拡張できる構成を目指します。

---

## 1. コンセプトと設計方針

1. **ActiveRecord ファースト**：すべてのデータを SQLite に格納し、Web 画面（Sinatra）からも対話コンソール（IRB）からも同じ ActiveRecord モデル・`scope` で扱えるようにする。
2. **完全ノービルド＆オフライン完結**：Node.js やフロントエンドのビルドツールは一切使わない。Chart.js や CSS は静的ファイルとして `public/vendor/` に同梱し、社内プロキシやオフライン環境でも確実に動作させる。
3. **Ruby 7-zip 版との高い親和性**：C 拡張の現地ビルドを避け、Pure Ruby の gem と Windows 向けプリコンパイル済みバイナリ（`x64-mingw-ucrt`）のみで構成する。
4. **無理な共通化をしない拡張性**：「取り込み履歴（パイプライン）」と「横断検索」だけを共通基盤とし、データ本体は A・B・C それぞれに素直なテーブル・モデルを持たせることで ActiveRecord の書き心地を保つ。

---

## 2. 技術スタック

| レイヤー | 採用技術 | 選定理由（7-zip 版・ノービルド視点） |
| :--- | :--- | :--- |
| **言語・実行環境** | **Ruby 4.1**（RubyInstaller `x64-mingw-ucrt` 7-zip 版） | 管理者権限不要。ロングパス対応や省メモリ化、Ractor 安定化（Ractor-local GC）の恩恵を受けられる。自宅と職場で完全同一バージョン・同一ビルド系統を揃える |
| **Web フレームワーク** | `sinatra` + `puma`（または `webrick`）+ `erb` | 軽量で見通しが良く、ルーティングと View が直感的 |
| **ORM / DB** | `activerecord` + `sqlite3`（+ `sinatra-activerecord`） | Rails なしで ActiveRecord を単体利用。`sqlite3` は Windows 向けバイナリ gem あり |
| **グラフ描画** | `Chart.js`（`chart.umd.min.js`）＋ `chartjs-plugin-zoom` | 静的ファイル同梱でノービルド動作。Ruby の集計結果を JSON で渡すだけでズーム・パン対応の時系列グラフを描画 |
| **UI スタイリング** | `Pico.css`（1 ファイル CSS） | クラス指定ほぼ不要で素の HTML がモダンな見た目になる |
| **部分更新（任意）** | `HTMX`（`htmx.min.js`） | 必要になった際に 1 ファイル追加するだけで、Sinatra の HTML 断片で動的検索を実現 |
| **データ解析（段階導入）** | **Phase 1**: `csv`（標準）, `roo` / `rubyXL`（Excel 読込）, `caxlsx`（Excel 出力）<br>**Phase 2**: Ruby 標準（正規表現・パターンマッチ）<br>**Phase 3**: `pdf-reader`（PDF テキスト抽出） | いずれも Pure Ruby で動作し、Windows 7-zip 版への持ち込みが容易 |

---

## 3. アーキテクチャ全体像

ブラウザ UI（Sinatra）と対話コンソール（IRB）が **同一の `config/environment.rb`（ActiveRecord モデル群と SQLite DB）を共有** します。

```mermaid
flowchart TD
    subgraph UI ["ユーザー接点"]
        Browser["ブラウザ (Sinatra + ERB + Chart.js)"]
        IRB["IRB コンソール (bin/console.bat)"]
    end

    subgraph App ["Ruby アプリケーション層"]
        Routes["Routes (A:ダッシュボード / B:ログ / C:資料検索)"]
        Importers["Importers::Base 継承クラス群 (CSV / Excel / Log / PDF)"]
        Models["ActiveRecord Models (scope / 集計 / 検索)"]
    end

    subgraph Storage ["ローカルストレージ"]
        SQLite[("SQLite3 DB (db/app.sqlite3)")]
        RawFiles["取り込み元ファイル保管 (任意)"]
    end

    Browser --> Routes
    Routes --> Models
    Routes --> Importers
    IRB --> Models
    IRB --> Importers
    Importers --> Models
    Importers -.-> RawFiles
    Models --> SQLite
```

### A → B → C へ自然に伸ばすための 3 つの設計ポイント

1. **共通の「取り込みバッチ（`ImportBatch`）」管理**
   * CSV でもログでも PDF でも、取り込み単位を `import_batches` テーブルに記録します。
   * ファイルの SHA256 ハッシュを保存して**二重取り込みを自動防止**し、万が一フォーマットが崩れていた場合も**バッチ単位でまるごと削除（ロールバック）**できるようにします。
2. **プラグイン式の Importer 設計（`Importers::Base`）**
   * 新しいデータ形式（新しい種類の Excel、システムログ、PDF など）を扱いたくなったら、`importers/` 配下にサブクラスを 1 ファイル追加するだけで拡張できます。
   * Ruby のパターンマッチやブロック構文を活かして、パース処理を気持ちよく書ける設計にします。
3. **ドメイン別テーブル ＋ 将来の FTS5 横断検索**
   * A・B・C のデータは無理に 1 つの汎用テーブルに押し込めず、それぞれ専用の ActiveRecord モデルにします（集計・型・バリデーションが綺麗に書けるため）。
   * Phase 3 で「A・B・C を跨いでキーワード検索したい」となったタイミングで、SQLite の **FTS5（全文検索仮想テーブル）** を追加し、各モデル保存時のコールバック（`after_save`）で検索インデックスへ同期させます。

---

## 4. データベース設計

```mermaid
erDiagram
    IMPORT_BATCHES ||--o{ METRIC_RECORDS : "has_many (Phase 1: A)"
    IMPORT_BATCHES ||--o{ LOG_ENTRIES : "has_many (Phase 2: B)"
    IMPORT_BATCHES ||--o{ DOCUMENTS : "has_many (Phase 3: C)"

    IMPORT_BATCHES {
        integer id PK
        string source_type "例: sales_csv, app_log, pdf_doc"
        string file_name
        string file_hash "SHA256 (二重取り込み防止)"
        integer record_count
        string status "success / failed"
        text error_message
        datetime imported_at
    }

    METRIC_RECORDS {
        integer id PK
        integer import_batch_id FK
        string dataset_name "データ種別名"
        date recorded_on "集計対象日"
        string category "部署・分類など"
        string sub_category "細分類"
        string title "項目名・案件名"
        decimal amount "数値・金額・件数"
        text metadata "追加項目 (JSON)"
        datetime created_at
    }

    LOG_ENTRIES {
        integer id PK
        integer import_batch_id FK
        datetime occurred_at
        string level "INFO / WARN / ERROR"
        string component "出力元モジュール"
        text message
        text context "構造化データ (JSON)"
    }

    DOCUMENTS {
        integer id PK
        integer import_batch_id FK
        string file_path
        string title
        string doc_type "pdf / xlsx / csv"
        text body_text "抽出テキスト"
        string tags "カンマ区切りまたは別テーブル"
        datetime file_updated_at
    }
```

> [!TIP]
> **Phase 1 のモデル名について**
> 図では汎用的に `METRIC_RECORDS` としていますが、実際の職場データ（例：売上明細、工数実績、問い合わせ件数など）が決まっていれば、そのまま業務に即した具体的なモデル名（例：`WorkLog`, `SalesItem`）にする方が ActiveRecord らしく快適に扱えます。業務データが複数種類ある場合は、モデルとテーブルを素直に追加していく方針がおすすめです。

---

## 5. ディレクトリ構成

機能が増えても迷子にならない、シンプルで見通しの良い構成です。

```text
my-data-hub/
├── app.rb                     # Sinatra アプリ本体（共通設定・各ルートをマウント）
├── config/
│   └── environment.rb         # Bundler / DB接続 / models・importers の読み込み
├── db/
│   ├── migrate/               # ActiveRecord マイグレーションファイル
│   └── app.sqlite3            # SQLite データベース本体（.gitignore 対象）
├── models/
│   ├── import_batch.rb        # 共通：取り込み履歴モデル
│   ├── metric_record.rb       # Phase 1 (A)：定期データモデル
│   ├── log_entry.rb           # Phase 2 (B)：ログモデル
│   └── document.rb            # Phase 3 (C)：資料カタログモデル
├── importers/
│   ├── base.rb                # 共通：ファイルハッシュ計算・トランザクション管理
│   └── sample_csv_importer.rb # Phase 1 (A)：CSV/Excel パーサー
├── services/
│   └── time_series_aggregator.rb # 共通：時系列集計（粒度切替・欠損日補完・移動平均）
├── routes/
│   ├── dashboard.rb           # ダッシュボード・グラフ画面
│   ├── api.rb                 # 動的グラフ更新用の軽量 JSON API（/api/timeseries 等）
│   ├── records.rb             # 検索・一覧・エクスポート
│   └── imports.rb             # ファイルアップロード・履歴管理
├── views/
│   ├── layout.erb             # 共通レイアウト（ナビゲーション・Pico.css・Chart.js 読込）
│   ├── dashboard.erb
│   ├── records/
│   └── imports/
├── public/
│   ├── js/
│   │   └── timeseries.js      # Chart.js 動的更新・ズーム・クリックドリルダウン用（素の JS）
│   └── vendor/
│       ├── pico.min.css       # 静的配置（ノービルド）
│       ├── chart.umd.min.js   # 静的配置（ノービルド）
│       ├── hammer.min.js      # chartjs-plugin-zoom 依存（ドラッグ操作用）
│       ├── chartjs-plugin-zoom.min.js # ズーム・パン用（ノービルド）
│       └── htmx.min.js        # 必要に応じて追加
├── bin/
│   ├── start.bat              # 職場用：7-zip 版 Ruby でサーバー起動＆ブラウザを開く
│   └── console.bat            # 職場用：ActiveRecord ロード済み IRB を起動
├── Gemfile
├── Gemfile.lock
├── Rakefile                   # rake db:migrate 等のタスク定義
└── vendor/
    └── bundle/                # 自宅でビルド・インストール済みの gem 一式
```

---

## 6. Phase 1（A：定期データ蓄積＆ダッシュボード）の機能詳細

まずは以下の 4 機能に絞って立ち上げます。

1. **データ取り込み画面（`/imports`）**
   * CSV（UTF-8 / Shift_JIS 自動判定）または Excel（`.xlsx`）をフォームからアップロード。
   * 取り込み種別（Importer）を選択して実行。トランザクション内で一括登録し、過去の取り込み履歴一覧と「バッチ単位の削除（やり直し）」ボタンを表示。
2. **ダッシュボード ＆ 動的時系列エクスプローラー（`/`）**
   * サマリーカード（総件数・合計値・前期比など）と、操作に応じてリアルタイムに更新される時系列グラフ。
   * **ノービルドで実現する動的時系列機能**：
     * **粒度・期間の動的切替**：画面上のボタンで `日別 / 週別 / 月別` や期間プリセット（`直近30日 / 3ヶ月 / 1年 / 任意期間`）、カテゴリフィルタを切り替えると、`fetch('/api/timeseries?...')` で集計 JSON を取得し、ページ再読み込みなしで `chart.update()` する。
     * **ズーム＆パン**：`chartjs-plugin-zoom` により、グラフ上をドラッグして特定期間へ拡大したり、左右にパン（横スクロール）して過去の推移を辿れる（リセットボタン付き）。
     * **欠損期間の自動補完＆比較表示**：Ruby 側の `TimeSeriesAggregator` でデータが存在しない日・週も `0` 埋めして時間軸を正確に揃え、チェックボックスで「カテゴリ別積み上げ」「移動平均線」「前年同期比較」を重ねて表示できる。
     * **クリックによるドリルダウン**：グラフ上の特定の棒や点（例：数値が急増した日）をクリックすると、その期間で絞り込んだ明細レコード一覧へ即座にジャンプ（または画面下部に動的に一覧表示）する。
   * > [!TIP]
     > `TimeSeriesAggregator` と `/api/timeseries` を共通部品として作っておくことで、**Phase 2（B：ログ解析）でも「エラーが急増した時間帯にズームして、スパイクをクリックすると該当ログ一覧が出る」**という操作がそのまま同じ仕組みで実現できます。
3. **検索・エクスポート画面（`/records`）**
   * キーワード、期間、カテゴリ、データ種別での絞り込み検索（ActiveRecord の `scope` をチェーンして実装）。
   * 絞り込んだ結果を **CSV または Excel（`.xlsx`）でダウンロード**（資料作成への転用用）。
4. **対話コンソール（`bin/console.bat`）**
   * `config/environment.rb` を読み込んだ状態で IRB を起動。
   * 画面にまだ作っていない複雑な集計やデータ確認を Ruby コードで直接試し、便利だったロジックをモデルの `scope` や画面機能に育てていくサイクルを回す。

---

## 7. 自宅開発 → 職場（Windows 11 / 7-zip 版）への展開フロー

### 事前確認チェックリスト（職場 PC で最初に 1 回だけ実施）
- [ ] RubyInstaller 7-zip 版をローカルフォルダに展開し、`ruby.exe -v` がセキュリティ制限でブロックされずに動くか
- [ ] `ruby -rwebrick -e "WEBrick::HTTPServer.new(BindAddress: '127.0.0.1', Port: 4567).start"` などで `http://127.0.0.1:4567` にブラウザからアクセスできるか

### 展開の仕組み（Ruby 4.1 前提の注意点）
1. **自宅と職場でビルド系統を完全一致させる**
   * 職場で **RubyInstaller 7-zip 版（`x64-mingw-ucrt`）** を使う場合、自宅も必ず同じ **RubyInstaller 4.1（`x64-mingw-ucrt`）** に揃えます（※Ruby 4.1 から提供された公式 `mswin` バイナリとは ABI が異なるため混在させない）。
   * Ruby 4.1 はリリース直後のため、`sqlite3` 等のネイティブ拡張 gem の 4.1 向けプリコンパイル済みバイナリがまだ揃っていない場合があります。**自宅側だけ Ruby+Devkit（MSYS2 付き）にしておく**ことで、自宅でビルドした C 拡張をそのまま `vendor/bundle/` に収めて職場へ持ち込めます。
2. **gem の同梱**：自宅にて `bundle config set --local path 'vendor/bundle'` を設定して `bundle install` を実行。これにより必要な gem 一式（ビルド済み拡張含む）がプロジェクト内の `vendor/bundle/` に収まる。
3. **職場への配置**：アプリフォルダ一式（`vendor/bundle/` と `public/vendor/` を含む）を職場へ配置し、`bin/start.bat` 内の相対パスで 7-zip 版の `ruby.exe` を呼び出す。

> [!NOTE]
> **Windows 版 Ruby 4.1 の機能制限と本アプリへの影響**
> * **JIT（ZJIT / YJIT）の対応差**：Windows 環境ではビルド系統によって ZJIT/YJIT の利用可否が異なりますが、本アプリのような個人用ローカルツールでは JIT なしでも実用上まったく問題ありません。
> * **`fork` 非対応**：Windows では従来通り `fork` が使えませんが、Puma のスレッドモード／WEBrick や ActiveRecord の動作には影響しません。将来 Phase 2・3 で大量のログや PDF を並列処理したくなった場合は、Ruby 4.1 で Ractor-local GC に対応し実用性が高まった **Ractor** を活用できます。
> * **ロングパス対応の恩恵**：Ruby 4.1 では Windows の 260 文字パス制限への対応が強化されているため、職場の深い共有フォルダ階層の Excel / PDF を扱う Phase 3 でも安心感が高まります。

> [!NOTE]
> `bin/start.bat` のイメージ：
> ```bat
> @echo off
> set RUBY_BIN=%~dp0..\..\ruby-4.1.x-x64\bin
> set PATH=%RUBY_BIN%;%PATH%
> start http://127.0.0.1:4567
> bundle exec ruby app.rb
> ```

---

## 8. 段階的ロードマップ

* **Phase 1（現在・MVP）**：基盤構築 ＋ **A（CSV / Excel 定期データ蓄積・検索・Chart.js ダッシュボード・IRB コンソール）**
* **Phase 2**：**B（ログ解析＆検索ビューア）** の追加
  * `LogEntry` モデルと `Importers::LogImporter`、`/logs` ルートを追加。
  * 時間帯別エラー件数の Chart.js グラフと、エラーメッセージ検索を実装。
* **Phase 3**：**C（PDF / Excel 資料横断検索カタログ）** ＋ **FTS5 横断検索**
  * `Document` モデルと `pdf-reader` / `roo` を使った本文テキスト抽出 Importer を追加。
  * SQLite FTS5 を導入し、ヘッダーの検索バーから「定期データ・ログ・資料」を横断検索できるように統合。
