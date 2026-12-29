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

  def test_metric_batch_filter_and_latest_strips_batch_id
    other_batch = ImportBatch.create!(
      source_type: "metric_csv_xlsx",
      file_name: "sales_dec.csv",
      file_hash: "other_batch_hash",
      record_count: 1,
      status: "success",
      imported_at: Time.current
    )
    Metric.create!(
      import_batch: other_batch,
      dataset_name: "売上実績",
      recorded_on: Date.new(2026, 12, 28),
      category: "開発部",
      title: "追加案件",
      amount: 500_000
    )

    assert_equal 2, Metric.by_batch(@batch.id).count
    assert_equal 1, Metric.by_batch(other_batch.id).count

    get "/api/records.json", batch_id: other_batch.id
    assert last_response.ok?
    rows = JSON.parse(last_response.body)
    assert_equal 1, rows.size
    assert_equal "追加案件", rows.first["項目名"]

    snap = MiruSnapshot.create!(
      title: "バッチ起点グラフ",
      source_dataset: "売上実績",
      source_filters: { "dataset" => "売上実績", "batch_id" => @batch.id.to_s },
      miru_json: sample_miru_json
    )

    get "/api/snapshots/#{snap.id}/latest"
    assert last_response.ok?
    latest = JSON.parse(last_response.body)
    assert_equal 3, latest["record_count"]
  end

  def test_miru_sources_api_documents_api_and_raw_mime_types
    log_batch = ImportBatch.create!(
      source_type: "app_log",
      file_name: "app.log",
      file_hash: "log_src_hash",
      record_count: 1,
      status: "success",
      imported_at: Time.current
    )
    LogEntry.create!(
      import_batch: log_batch,
      occurred_at: Time.current,
      level: "INFO",
      component: "api",
      message: "ok"
    )

    csv_doc = nil
    tsv_doc = nil
    json_doc = nil
    pdf_doc = nil
    note_doc = Document.create!(title: "手書きメモ", doc_type: "note", body_text: "メモ本文")

    Dir.mktmpdir do |dir|
      csv_path = File.join(dir, "table.csv")
      File.write(csv_path, "col1,col2\na,1\n", encoding: "UTF-8")
      imp_csv = Importers::DocumentImporter.new(csv_path, file_name: "table.csv", title: "一般CSV表")
      imp_csv.run!
      csv_doc = imp_csv.created_document

      tsv_path = File.join(dir, "table.tsv")
      File.write(tsv_path, "col1\tcol2\na\t1\n", encoding: "UTF-8")
      imp_tsv = Importers::DocumentImporter.new(tsv_path, file_name: "table.tsv", title: "一般TSV表")
      imp_tsv.run!
      tsv_doc = imp_tsv.created_document

      json_path = File.join(dir, "table.json")
      File.write(json_path, JSON.generate([{ "k" => "v" }]), encoding: "UTF-8")
      imp_json = Importers::DocumentImporter.new(json_path, file_name: "table.json", title: "JSON配列")
      imp_json.run!
      json_doc = imp_json.created_document

      # 最小のテキスト資料（pdf_doc の代わりに miru_loadable? == false を確認）
      txt_path = File.join(dir, "memo.txt")
      File.write(txt_path, "hello text", encoding: "UTF-8")
      imp_txt = Importers::DocumentImporter.new(txt_path, file_name: "memo.txt", title: "テキスト資料")
      imp_txt.run!
      pdf_doc = imp_txt.created_document

      get "/api/miru/sources"
      assert last_response.ok?
      sources = JSON.parse(last_response.body)
      assert_equal 1, sources["datasets"].size
      assert_equal 2, sources["datasets"].first["count"]
      assert_equal 1, sources["metric_batches"].size
      assert_equal 1, sources["log_batches"].size
      assert_equal 1, sources["total_log_count"]

      doc_ids = sources["documents"].map { |d| d["id"] }
      assert_includes doc_ids, csv_doc.id
      assert_includes doc_ids, tsv_doc.id
      assert_includes doc_ids, json_doc.id
      refute_includes doc_ids, pdf_doc.id
      refute_includes doc_ids, note_doc.id

      get "/api/documents/#{tsv_doc.id}"
      assert last_response.ok?
      meta = JSON.parse(last_response.body)
      assert_equal true, meta["miru_loadable"]
      assert_equal "/documents/#{tsv_doc.id}/raw", meta["raw_url"]
      assert_equal "table.tsv", meta["file_name"]

      get "/api/documents/999999"
      assert_equal 404, last_response.status
      assert_includes last_response.content_type, "application/json"

      get "/documents/#{tsv_doc.id}/raw"
      assert last_response.ok?
      assert_includes last_response.content_type, "text/tab-separated-values"

      get "/documents/#{json_doc.id}/raw"
      assert last_response.ok?
      assert_includes last_response.content_type, "application/json"

      # /documents 一覧・詳細の「Miru で開く」ボタン
      get "/documents"
      assert last_response.ok?
      assert_includes last_response.body, "/miru/?source=document&amp;document_id=#{csv_doc.id}"
      refute_includes last_response.body, "/miru/?source=document&amp;document_id=#{pdf_doc.id}"
      refute_includes last_response.body, "/miru/?source=document&amp;document_id=#{note_doc.id}"

      get "/documents/#{csv_doc.id}"
      assert last_response.ok?
      assert_includes last_response.body, "/miru/?source=document&amp;document_id=#{csv_doc.id}"

      get "/documents/#{pdf_doc.id}"
      assert last_response.ok?
      refute_includes last_response.body, "Miru で開く"

      # /imports 履歴の「Miru で開く」リンク
      get "/imports"
      assert last_response.ok?
      assert_includes last_response.body, "/miru/?batch_id=#{@batch.id}"
      assert_includes last_response.body, "/miru/?source=logs&amp;batch_id=#{log_batch.id}"
      assert_includes last_response.body, "/miru/?source=document&amp;document_id=#{csv_doc.id}"
      refute_includes last_response.body, "/miru/?source=document&amp;document_id=#{pdf_doc.id}"

      # /topics/:id の関連バッチに「Miru で開く」と batch_id 付きリンクが出ること
      topic = Topic.create!(title: "連携確認プロジェクト")
      topic.attach!(@batch)
      topic.attach!(log_batch)
      topic.attach!(csv_doc.import_batch)

      get "/topics/#{topic.id}"
      assert last_response.ok?
      assert_includes last_response.body, "/miru/?batch_id=#{@batch.id}"
      assert_includes last_response.body, "/records?batch_id=#{@batch.id}"
      assert_includes last_response.body, "/miru/?source=logs&amp;batch_id=#{log_batch.id}"
      assert_includes last_response.body, "/miru/?source=document&amp;document_id=#{csv_doc.id}"

      # cleanup created docs (removes stored files)
      [csv_doc, tsv_doc, json_doc, pdf_doc].each(&:destroy!)
    end
  end

  def test_sync_import_shows_quick_open_miru_card
    Tempfile.create(["quick", ".csv"]) do |f|
      f.write("日付,部署,項目名,金額\n2026-12-20,営業部,即開案件,42000\n")
      f.flush
      upload = Rack::Test::UploadedFile.new(f.path, "text/csv", false, original_filename: "quick.csv")
      post "/imports", file: upload, source_type: "metric_csv_xlsx"
      assert last_response.redirect?
    end

    new_batch = ImportBatch.recent.first
    follow_redirect!
    assert last_response.ok?
    assert_includes last_response.body, "取り込み完了:"
    assert_includes last_response.body, "/miru/?batch_id=#{new_batch.id}"
    assert_includes last_response.body, "/records?batch_id=#{new_batch.id}"
  end
end
