# frozen_string_literal: true
# ↑ Ruby 2.3 以降で普及したマジックコメント。文字列リテラルをデフォルトで不変(freeze)にし、
#   不要なオブジェクト生成を抑えて省メモリ・高速化します。

# ==============================================================================
# config/environment.rb
# ------------------------------------------------------------------------------
# Web アプリ (Sinatra) と 対話コンソール (bin/console.bat) の両方が最初に読み込む
# 共通ブートストラップです。ここで DB 接続とモデル・サービス・Importer を一括ロードします。
# ==============================================================================

require "bundler/setup" # Gemfile / vendor/bundle 配下の gem パスを自動設定
require "fileutils"
require "logger"
require "active_record"

module RuQuery
  # プロジェクトのルートディレクトリ（このファイルの 1 つ上）
  ROOT = File.expand_path("..", __dir__)

  # 実行環境（未指定時は "development"、テスト時は "test"）
  def self.env
    ENV.fetch("RACK_ENV", "development")
  end

  # SQLite データベースファイルの保存先パス
  # 環境変数 RUQUERY_DB で差し替え可能。未指定時は環境に応じて app.sqlite3 / test.sqlite3 を使う
  def self.db_path
    ENV.fetch("RUQUERY_DB") do
      filename = env == "test" ? "test.sqlite3" : "app.sqlite3"
      File.join(ROOT, "db", filename)
    end
  end

  # ActiveRecord 8.1 で SQLite3 へ直接接続（sinatra-activerecord を使わないシンプル構成）
  def self.connect_db!
    FileUtils.mkdir_p(File.dirname(db_path))

    # ローカル業務ツールとして、ログ・取り込み日時等の保存・検索をローカル時刻（JST）で統一
    ActiveRecord.default_timezone = :local

    ActiveRecord::Base.establish_connection(
      adapter: "sqlite3",
      database: db_path,
      timeout: 5000,
      # ActiveRecord 8 からは SQLite の PRAGMA を接続設定の pragmas: ハッシュで安全に指定可能
      pragmas: {
        journal_mode: :wal,     # 読み書き同時実行に強い WAL モード
        foreign_keys: true,     # 外部キー制約を有効化
        synchronous: :normal    # ローカルツール向けに安全性と書き込み速度を両立
      }
    )

    # SQL_LOG=1 を付けて起動すると発行 SQL を標準出力へ出す（デバッグ用）
    if env == "development" && ENV["SQL_LOG"] == "1"
      ActiveRecord::Base.logger = Logger.new($stdout)
    end
  end

  # DB 接続後、アプリケーション層（models / services / importers）を読み込む
  def self.load_app!
    connect_db!

    %w[models services].each do |dir|
      Dir.glob(File.join(ROOT, dir, "**", "*.rb")).sort.each { |f| require f }
    end

    # Importers::Base を継承するサブクラスより先に base.rb を必ず読み込む
    base_importer = File.join(ROOT, "importers", "base.rb")
    require base_importer if File.exist?(base_importer)
    Dir.glob(File.join(ROOT, "importers", "**", "*.rb")).sort.each do |f|
      next if f == base_importer

      require f
    end
  end
end

RuQuery.load_app!
