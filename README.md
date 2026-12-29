# RuQuery

Windows 11（RubyInstaller 7-zip 版・オフライン完結）で動作する、ActiveRecord ファーストのローカル業務データハブです。

- **構造化データの蓄積・検索・集計**：CSV（UTF-8 / Shift_JIS）・Excel（`.xlsx`）を SQLite に取り込み、Sinatra ダッシュボードと IRB コンソールの両方から ActiveRecord モデルで扱えます。
- **Miru 統合 BI（`/miru/`）**：[`masapico/miru`](https://github.com/masapico/miru) を `vendor/miru`（git submodule）として同梱。Miru 本体は無改造のまま、`/miru/` 経由で RuQuery のデータを直接読み込み、吹き出しコメント付きスナップショット（`.miru.json`）を DB 保存し、「保存時点の再現」と「最新データでのその後の変化」をワンクリックで切り替えられます。

## セットアップ（開発環境）

```powershell
git clone --recurse-submodules https://github.com/masapico/ruquery.git
cd ruquery
bundle install
bundle exec rake db:migrate
bundle exec rake db:seed   # 任意：サンプルデータ投入
```

既に clone 済みの環境で `vendor/miru` を取得・更新する場合：

```powershell
git submodule update --init --recursive
```

## 起動方法

- **Web アプリ**：`bundle exec ruby app.rb`（または `bin\start.bat`）→ `http://127.0.0.1:4567`
- **IRB コンソール**：`bin\console.bat`（`Metric` / `ImportBatch` / `MiruSnapshot` がロード済み）
- **テスト実行**：`bundle exec rake test`

## 主な画面

| パス | 機能 |
| :--- | :--- |
| `/` | クイック時系列ダッシュボード（粒度切替・移動平均・前年同期比較・ズーム/パン・クリックドリルダウン） |
| `/records` | 明細検索・CSV / Excel エクスポート・「Miru で分析」起動 |
| `/snapshots` | 保存済み Miru スナップショット一覧（コメント検索・保存時点／最新データ切替・ダウンロード） |
| `/miru/` | RuQuery 連携モードの Miru（データセット直接読込・DB 保存・最新データ追従） |
| `/imports` | CSV / Excel アップロード取り込み・SHA256 二重取り込み防止・バッチ単位削除 |

設計の詳細や今後のロードマップは [memo.md](memo.md) を参照してください。
