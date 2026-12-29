# frozen_string_literal: true

# ==============================================================================
# Rakefile
# ------------------------------------------------------------------------------
# Rails を使わず ActiveRecord 8.1 単体でマイグレーションやテストを実行するための
# 軽量タスク定義です（`bundle exec rake db:migrate` / `db:seed` / `test` など）。
# ==============================================================================

require_relative "config/environment"
require "rake/testtask"

MIGRATIONS_PATH = File.join(RuQuery::ROOT, "db", "migrate")
SCHEMA_PATH = File.join(RuQuery::ROOT, "db", "schema.rb")

# 現在のテーブル定義を db/schema.rb へ書き出す（開発時のスキーマ確認用）
def dump_schema!
  return if RuQuery.env == "test"

  File.open(SCHEMA_PATH, "w:utf-8") do |file|
    ActiveRecord::SchemaDumper.dump(ActiveRecord::Base.connection_pool, file)
  end
end

namespace :db do
  desc "未適用の ActiveRecord マイグレーションを実行"
  task :migrate do
    FileUtils.mkdir_p(MIGRATIONS_PATH)
    # ActiveRecord 6+ で導入された MigrationContext を使ってマイグレーションを実行
    context = ActiveRecord::MigrationContext.new(MIGRATIONS_PATH)
    context.migrate
    dump_schema!
    puts "Migrated #{RuQuery.db_path} (version: #{context.current_version})"
  end

  desc "直前のマイグレーションをロールバック（STEP=n で複数段戻し可能）"
  task :rollback do
    step = ENV.fetch("STEP", "1").to_i
    context = ActiveRecord::MigrationContext.new(MIGRATIONS_PATH)
    context.rollback(step)
    dump_schema!
    puts "Rolled back #{step} step(s) (version: #{context.current_version})"
  end

  desc "マイグレーションの適用状況を表示"
  task :status do
    FileUtils.mkdir_p(MIGRATIONS_PATH)
    context = ActiveRecord::MigrationContext.new(MIGRATIONS_PATH)
    puts "Database: #{RuQuery.db_path}"
    puts format("%-8s %-16s %s", "Status", "Migration ID", "Migration Name")
    puts "-" * 50
    context.migrations_status.each do |status, version, name|
      puts format("%-8s %-16s %s", status, version, name)
    end
  end

  desc "SQLite DB を作り直してマイグレーションを再実行"
  task :reset do
    ActiveRecord::Base.connection_pool.disconnect!
    # WAL モードで生成される -wal / -shm ファイルも併せて削除
    [RuQuery.db_path, "#{RuQuery.db_path}-wal", "#{RuQuery.db_path}-shm"].each do |path|
      FileUtils.rm_f(path)
    end
    RuQuery.connect_db!
    Rake::Task["db:migrate"].invoke
  end

  desc "db/seeds.rb からサンプルデータを投入"
  task :seed do
    seeds = File.join(RuQuery::ROOT, "db", "seeds.rb")
    if File.exist?(seeds)
      load seeds
      puts "Loaded seeds from #{seeds}"
    else
      puts "No db/seeds.rb found."
    end
  end
end

namespace :search do
  desc "SQLite FTS5 横断検索インデックスを全データから再構築"
  task :rebuild do
    count = Services::SearchIndex.rebuild!
    puts "Rebuilt FTS5 search index (#{count} entries)"
  end
end

desc "閉域環境持ち込み用 ZIP パッケージを dist/ に作成（RUBY_DIR=パス で Ruby 同梱可）"
task :package do
  script = File.join(RuQuery::ROOT, "bin", "package.ps1")
  cmd = ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script]
  cmd += ["-RubyDir", ENV["RUBY_DIR"]] if ENV["RUBY_DIR"] && !ENV["RUBY_DIR"].empty?
  cmd += ["-OutputDir", ENV["OUTPUT_DIR"]] if ENV["OUTPUT_DIR"] && !ENV["OUTPUT_DIR"].empty?
  cmd += ["-NoZip"] if ENV["NO_ZIP"] == "1"
  sh(*cmd)
end

# `bundle exec rake test`（または `bundle exec rake`）で test/**/*_test.rb を一括実行
Rake::TestTask.new(:test) do |t|
  t.libs << "test"
  t.pattern = "test/**/*_test.rb"
  t.warning = false
end

task default: :test
