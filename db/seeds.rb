# frozen_string_literal: true

require "csv"
require "date"
require "fileutils"

sample_dir = File.join(RuQuery::ROOT, "db", "samples")
FileUtils.mkdir_p(sample_dir)
sample_csv = File.join(sample_dir, "sample_sales.csv")

# Generate deterministic 14-month sample dataset ending today
rng = Random.new(20261229)
end_date = Date.today
start_date = end_date << 14

categories = {
  "営業部" => { sub: %w[新規開拓 既存フォロー], base: 45_000, titles: %w[クラウド契約 保守更新 コンサル案件] },
  "開発部" => { sub: %w[機能開発 インフラ], base: 32_000, titles: %w[受託開発 システム改修 技術支援] },
  "サポート部" => { sub: %w[一次対応 導入支援], base: 18_000, titles: %w[オンボーディング トレーニング 定期点検] }
}

CSV.open(sample_csv, "w:utf-8") do |csv|
  csv << %w[日付 データ種別 部署 細分類 項目名 金額 担当者]

  (start_date..end_date).each do |date|
    # Skip weekends & occasional random days to demonstrate missing-day 0-fill
    next if date.saturday? || date.sunday?
    next if rng.rand < 0.08

    # Slight upward trend + quarter-end spike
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

begin
  batch = Importers::MetricImporter.new(sample_csv, file_name: "sample_sales.csv").run!
  puts "Seeded #{batch.record_count} metrics from #{sample_csv} (Batch ##{batch.id})"
rescue Importers::DuplicateImportError
  puts "Sample data already seeded (#{Metric.count} metrics in DB)."
end
