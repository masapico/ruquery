# frozen_string_literal: true

# ==============================================================================
# db/seeds.rb
# ------------------------------------------------------------------------------
# `bundle exec rake db:seed` で実行されるサンプルデータ投入スクリプト。
# 14 ヶ月分の疑似売上 CSV（db/samples/sample_sales.csv）を生成し、
# 実際の Importers::MetricImporter 経由で取り込みます（前年同期比較も試せる期間設定）。
# ==============================================================================

require "csv"
require "date"
require "fileutils"

sample_dir = File.join(RuQuery::ROOT, "db", "samples")
FileUtils.mkdir_p(sample_dir)
sample_csv = File.join(sample_dir, "sample_sales.csv")

# 固定シード値の乱数生成器を使うことで、毎回同じ再現性のあるサンプルデータを生成
rng = Random.new(20261229)
end_date = Date.today
start_date = end_date << 14 # 14 ヶ月前

categories = {
  "営業部" => { sub: %w[新規開拓 既存フォロー], base: 45_000, titles: %w[クラウド契約 保守更新 コンサル案件] },
  "開発部" => { sub: %w[機能開発 インフラ], base: 32_000, titles: %w[受託開発 システム改修 技術支援] },
  "サポート部" => { sub: %w[一次対応 導入支援], base: 18_000, titles: %w[オンボーディング トレーニング 定期点検] }
}

CSV.open(sample_csv, "w:utf-8") do |csv|
  csv << %w[日付 データ種別 部署 細分類 項目名 金額 担当者]

  (start_date..end_date).each do |date|
    # 土日と一部平日をあえてスキップし、グラフの欠損日 0 埋めが確認しやすいデータにする
    next if date.saturday? || date.sunday?
    next if rng.rand < 0.08

    # 右肩上がりトレンド ＋ 四半期末（3/6/9/12 月）のスパイクを演出
    months_from_start = ((date.year - start_date.year) * 12) + (date.month - start_date.month)
    trend = 1.0 + (months_from_start * 0.025)
    quarter_boost = [3, 6, 9, 12].include?(date.month) ? 1.25 : 1.0

    categories.each do |cat, conf|
      next if rng.rand < 0.25

      amount = (conf[:base] * trend * quarter_boost * (0.7 + rng.rand * 0.7)).round(-2)
      csv << [
        date.iso8601,
        "売上実績",
        cat,
        conf[:sub].sample(random: rng),
        conf[:titles].sample(random: rng),
        amount.to_i,
        %w[佐藤 鈴木 高橋 田中].sample(random: rng)
      ]
    end
  end
end

# すでに同一サンプルが取り込み済みの場合は二重登録せずメッセージだけ出力
begin
  batch = Importers::MetricImporter.new(sample_csv, file_name: "sample_sales.csv").run!
  puts "Seeded #{batch.record_count} metrics from #{sample_csv} (Batch ##{batch.id})"
rescue Importers::DuplicateImportError
  puts "Sample data already seeded (#{Metric.count} metrics in DB)."
end

# ------------------------------------------------------------------------------
# Phase 4: サンプルログ（テキスト・JSONL・アクセスログ・複数行スタックトレース・エラーバースト）
# ------------------------------------------------------------------------------
sample_log = File.join(sample_dir, "sample_app.log")
log_rng = Random.new(20261230)
base_time = Time.new(end_date.year, end_date.month, end_date.day, 0, 0, 0)

File.open(sample_log, "w:utf-8") do |f|
  24.times do |hour|
    # 14時台に障害スパイク（DB 接続タイムアウト）を演出
    burst = (hour == 14) ? 18 : 6
    burst.times do |i|
      t = base_time + (hour * 3600) + ((i * (3600 / burst)) + log_rng.rand(40))
      ts = t.strftime("%Y-%m-%d %H:%M:%S")

      if hour == 14 && log_rng.rand < 0.65
        if log_rng.rand < 0.2
          f.puts "#{ts} [FATAL] billing: Database connection pool exhausted timeout_ms=5000 pool_size=20"
          f.puts "  from /app/services/billing_worker.rb:88:in `charge'"
          f.puts "  from /app/jobs/invoice_job.rb:42:in `perform'"
        else
          f.puts "#{ts} [ERROR] db_pool: Connection timeout while executing query retry=#{log_rng.rand(1..3)} duration_ms=#{log_rng.rand(3000..5200)}"
        end
      elsif log_rng.rand < 0.2
        f.puts JSON.generate(
          timestamp: t.iso8601,
          level: log_rng.rand < 0.35 ? "WARN" : "INFO",
          component: %w[auth api worker].sample(random: log_rng),
          message: log_rng.rand < 0.35 ? "Slow query detected" : "Background job completed",
          duration_ms: log_rng.rand(80..950),
          user_id: log_rng.rand(100..150)
        )
      elsif log_rng.rand < 0.25
        apache_ts = t.strftime("%d/%b/%Y:%H:%M:%S +0900")
        status = (hour == 14 && log_rng.rand < 0.5) ? 503 : [200, 200, 200, 404].sample(random: log_rng)
        f.puts %(10.0.0.#{log_rng.rand(1..20)} - - [#{apache_ts}] "GET /api/orders/#{log_rng.rand(1..99)} HTTP/1.1" #{status} #{log_rng.rand(256..4096)})
      else
        level = log_rng.rand < 0.15 ? "WARN" : "INFO"
        comp = %w[api auth scheduler billing].sample(random: log_rng)
        msg = level == "WARN" ? "Rate limit approaching threshold=80%" : "Request processed successfully"
        f.puts "#{ts} [#{level}] #{comp}: #{msg} req_id=req_#{hour}_#{i}"
      end
    end
  end
end

begin
  log_batch = Importers::LogImporter.new(sample_log, file_name: "sample_app.log").run!
  puts "Seeded #{log_batch.record_count} log entries from #{sample_log} (Batch ##{log_batch.id})"
rescue Importers::DuplicateImportError
  puts "Sample logs already seeded (#{LogEntry.count} log entries in DB)."
end
