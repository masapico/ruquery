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

  def test_timeseries_api_returns_json
    get "/api/timeseries", granularity: "day", preset: "30d", stacked: "1", moving_average: "1"
    assert last_response.ok?
    payload = JSON.parse(last_response.body)
    assert_equal "day", payload["granularity"]
    assert_equal 1, payload["summary"]["total_count"]
    assert_equal 150_000.0, payload["summary"]["total_amount"]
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
