# frozen_string_literal: true

require_relative "test_helper"

class MiruIntegrationTest < Minitest::Test
  include Rack::Test::Methods
  include RuQueryTestHelper

  def app
    RuQueryApp
  end

  def setup
    super
    @batch = ImportBatch.create!(
      source_type: "metric_csv_xlsx",
      file_name: "sales.csv",
      file_hash: "cafe1234",
      record_count: 2,
      status: "success",
      imported_at: Time.current
    )
    Metric.create!(
      import_batch: @batch,
      dataset_name: "売上実績",
      recorded_on: Date.new(2026, 10, 15),
      category: "営業部",
      sub_category: "新規",
      title: "10月案件",
      amount: 100_000,
      metadata: { "地域" => "東京" }
    )
    Metric.create!(
      import_batch: @batch,
      dataset_name: "売上実績",
      recorded_on: Date.new(2026, 12, 15),
      category: "営業部",
      sub_category: "更新",
      title: "12月案件",
      amount: 250_000,
      metadata: { "地域" => "大阪" }
    )
  end

  def sample_miru_json
    JSON.generate(
      format: "miru-project",
      version: 1,
      savedAt: "2026-10-31T00:00:00.000Z",
      source: { name: "sales.json", size: 100, sha256: "abc", columns: %w[日付 金額・数値] },
      data: { encoding: "base64", bytes: Base64.strict_encode64("[]") },
      load: { format: "auto", encoding: "auto", tz: "JST", fyStart: 4 },
      columns: [],
      chart: {
        chartType: "line",
        x: "日付",
        ys: [{ name: "金額・数値", right: false }],
        range: { from: 1_790_812_800_000, to: 1_793_404_800_000 },
        labels: { title: "売上推移", subtitle: "10月スパイク分析" },
        annotations: [
          { x: 1_792_022_400_000, y: 100_000, axis: "y", text: "キャンペーン開始", dx: 0, dy: -20 }
        ]
      }
    )
  end

  def test_miru_route_serves_wrapped_index_and_blocks_disallowed_paths
    get "/miru?dataset=test"
    assert last_response.redirect?
    assert_includes last_response.location, "/miru/?dataset=test"

    get "/miru/"
    assert last_response.ok?
    assert_includes last_response.body, "connect-src 'self'"
    assert_includes last_response.body, "/js/ruquery_miru_bridge.js"

    get "/miru/vendor/chartjs/hammer.min.js"
    assert last_response.ok?

    get "/miru/tests/project.test.js"
    assert_equal 404, last_response.status

    get "/miru/js/../../app.rb"
    assert_equal 404, last_response.status
  end

  def test_records_json_and_datasets_api
    get "/api/datasets"
    assert last_response.ok?
    data = JSON.parse(last_response.body)
    assert_equal ["売上実績"], data["datasets"]

    get "/api/records.json", dataset: "売上実績"
    assert last_response.ok?
    rows = JSON.parse(last_response.body)
    assert_equal 2, rows.size
    assert_equal "2026-10-15", rows.first["日付"]
    assert_equal "東京", rows.first["地域"]
  end

  def test_snapshot_api_create_read_update_and_latest_mode
    post "/api/snapshots",
         JSON.generate(
           tags: "月次報告, 営業部",
           source_dataset: "売上実績",
           miru_json: sample_miru_json
         ),
         { "CONTENT_TYPE" => "application/json" }
    assert_equal 201, last_response.status

    created = JSON.parse(last_response.body)
    assert_equal "売上推移", created["title"]
    assert_equal 1, created["annotations_count"]
    assert_equal true, created["live_source"]

    snap = MiruSnapshot.find(created["id"])
    assert_includes snap.comments_text, "キャンペーン開始"

    get "/api/snapshots/#{snap.id}/latest"
    assert last_response.ok?
    latest = JSON.parse(last_response.body)
    assert_equal "latest", latest["mode"]
    assert_equal 2, latest["record_count"]

    latest_proj = JSON.parse(latest["miru_json"])
    assert_equal "gzip+base64", latest_proj["data"]["encoding"]
    assert_nil latest_proj["source"]["sha256"]
    assert_nil latest_proj["chart"]["range"]["to"]
    assert_equal "キャンペーン開始", latest_proj["chart"]["annotations"].first["text"]

    # Gzip 展開すると最新の 2 件が入っていること
    gz = Zlib::GzipReader.new(StringIO.new(Base64.decode64(latest_proj["data"]["bytes"])))
    decoded_rows = JSON.parse(gz.read)
    assert_equal 2, decoded_rows.size
    assert_equal "12月案件", decoded_rows.last["項目名"]

    put "/api/snapshots/#{snap.id}",
        JSON.generate(title: "売上推移（更新）", miru_json: sample_miru_json),
        { "CONTENT_TYPE" => "application/json" }
    assert last_response.ok?
    assert_equal "売上推移（更新）", MiruSnapshot.find(snap.id).title
  end

  def test_snapshots_page_and_delete
    snap = MiruSnapshot.create!(
      title: "テストグラフ",
      tags: "検証",
      source_dataset: "売上実績",
      miru_json: sample_miru_json
    )

    get "/snapshots", q: "キャンペーン"
    assert last_response.ok?
    assert_includes last_response.body, "テストグラフ"
    assert_includes last_response.body, "/miru/?snapshot_id=#{snap.id}&amp;mode=latest"

    post "/snapshots/#{snap.id}/delete"
    assert last_response.redirect?
    assert_equal 0, MiruSnapshot.count
  end
end
