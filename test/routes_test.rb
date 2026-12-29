# frozen_string_literal: true

require_relative "test_helper"

class RoutesTest < Minitest::Test
  include Rack::Test::Methods
  include RuQueryTestHelper

  def app
    RuQueryApp
  end

  def setup
    super
    @batch = ImportBatch.create!(
      source_type: "metric_csv_xlsx",
      file_name: "seed.csv",
      file_hash: "deadbeef",
      record_count: 1,
      status: "success",
      imported_at: Time.current
    )
    Metric.create!(
      import_batch: @batch,
      dataset_name: "売上実績",
      recorded_on: Date.new(2026, 12, 20),
      category: "営業部",
      sub_category: "新規",
      title: "クラウド契約",
      amount: 150_000,
      metadata: { "担当者" => "佐藤" }
    )
  end

  def test_records_batch_id_filter_and_removed_timeseries_api
    other_batch = ImportBatch.create!(
      source_type: "metric_csv_xlsx",
      file_name: "other.csv",
      file_hash: "otherhash",
      record_count: 1,
      status: "success",
      imported_at: Time.current
    )
    Metric.create!(
      import_batch: other_batch,
      dataset_name: "別データ",
      recorded_on: Date.new(2026, 12, 21),
      category: "開発部",
      title: "別バッチ案件",
      amount: 99_000
    )

    get "/records", batch_id: @batch.id
    assert last_response.ok?
    assert_includes last_response.body, "クラウド契約"
    assert_includes last_response.body, "取り込みバッチ ##{@batch.id}"
    refute_includes last_response.body, "別バッチ案件"

    get "/api/timeseries"
    assert_equal 404, last_response.status
  end

  def test_records_search_and_exports
    get "/records", q: "クラウド"
    assert last_response.ok?
    assert_includes last_response.body, "クラウド契約"

    get "/records/export.csv", q: "クラウド"
    assert last_response.ok?
    assert_includes last_response.content_type, "text/csv"
    assert last_response.body.force_encoding(Encoding::UTF_8).start_with?("\uFEFF")
    assert_includes last_response.body.force_encoding(Encoding::UTF_8), "クラウド契約"

    get "/records/export.xlsx", q: "クラウド"
    assert last_response.ok?
    assert_includes last_response.content_type, "spreadsheetml"
    # XLSX files are ZIP archives starting with PK
    assert last_response.body.b.start_with?("PK".b)
  end

  def test_imports_page_and_batch_delete
    get "/imports"
    assert last_response.ok?
    assert_includes last_response.body, "seed.csv"

    post "/imports/#{@batch.id}/delete"
    assert last_response.redirect?
    assert_equal 0, ImportBatch.count
    assert_equal 0, Metric.count
  end
end
