# frozen_string_literal: true

require_relative "test_helper"
require "caxlsx"

class ImporterTest < Minitest::Test
  include RuQueryTestHelper

  def test_imports_utf8_csv_and_prevents_duplicates
    csv_content = <<~CSV
      日付,部署,細分類,項目名,金額,担当者
      2026-12-01,営業部,新規,A社契約,"120,000",佐藤
      2026-12-02,開発部,改修,機能追加,80000,鈴木
    CSV

    Tempfile.create(["sales", ".csv"]) do |f|
      f.binmode
      f.write("\xEF\xBB\xBF".b + csv_content.b)
      f.flush

      batch = Importers::MetricImporter.new(f.path, file_name: "sales.csv", dataset_name: "売上").run!
      assert batch.success?
      assert_equal 2, batch.record_count
      assert_equal 2, Metric.count

      first = Metric.chronological.first
      assert_equal "売上", first.dataset_name
      assert_equal Date.new(2026, 12, 1), first.recorded_on
      assert_equal "営業部", first.category
      assert_equal 120_000.0, first.amount.to_f
      assert_equal({ "担当者" => "佐藤" }, first.metadata)

      assert_raises(Importers::DuplicateImportError) do
        Importers::MetricImporter.new(f.path, file_name: "sales.csv").run!
      end

      # Batch rollback deletes metrics
      batch.destroy!
      assert_equal 0, Metric.count
    end
  end

  def test_imports_shift_jis_csv
    csv_content = "日付,部署,項目名,金額\r\n2026/12/10,サポート部,導入支援,50000\r\n"
    sjis = csv_content.encode(Encoding::Windows_31J)

    Tempfile.create(["sjis", ".csv"]) do |f|
      f.binmode
      f.write(sjis)
      f.flush

      batch = Importers::MetricImporter.new(f.path, file_name: "sjis.csv").run!
      assert_equal 1, batch.record_count
      assert_equal "サポート部", Metric.first.category
      assert_equal "導入支援", Metric.first.title
    end
  end

  def test_imports_xlsx_file
    package = Axlsx::Package.new
    package.workbook.add_worksheet(name: "Data") do |sheet|
      sheet.add_row %w[recorded_on category title amount]
      sheet.add_row ["2026-12-15", "開発部", "Excel案件", 95_000]
    end

    Tempfile.create(["metrics", ".xlsx"]) do |f|
      f.close
      package.serialize(f.path)

      batch = Importers::MetricImporter.new(f.path, file_name: "metrics.xlsx").run!
      assert_equal 1, batch.record_count
      assert_equal "Excel案件", Metric.first.title
      assert_equal 95_000.0, Metric.first.amount.to_f
    end
  end

  def test_records_failed_batch_on_invalid_row
    csv_content = "日付,部署,金額\n不正な日付,営業部,1000\n"

    Tempfile.create(["broken", ".csv"]) do |f|
      f.write(csv_content)
      f.flush

      assert_raises(Importers::ImportError) do
        Importers::MetricImporter.new(f.path, file_name: "broken.csv").run!
      end

      assert_equal 0, Metric.count
      batch = ImportBatch.last
      assert batch.failed?
      assert_includes batch.error_message, "日付を解釈できません"
    end
  end
end
