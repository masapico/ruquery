# frozen_string_literal: true

require_relative "test_helper"
require "tmpdir"

class UxImprovementsTest < Minitest::Test
  include Rack::Test::Methods
  include RuQueryTestHelper

  def app
    RuQueryApp
  end

  def test_html_404_renders_layout_error_page
    get "/documents/999999"
    assert_equal 404, last_response.status
    assert_includes last_response.content_type, "text/html"
    assert_includes last_response.body, "rq-header"
    assert_includes last_response.body, "ページが見つかりません"
    assert_includes last_response.body, "Document not found"
  end

  def test_api_404_returns_json
    get "/api/nonexistent"
    assert_equal 404, last_response.status
    assert_includes last_response.content_type, "application/json"
    body = JSON.parse(last_response.body)
    assert body["error"].present?

    get "/api/imports/999999/status"
    assert_equal 404, last_response.status
    assert_includes last_response.content_type, "application/json"
    body = JSON.parse(last_response.body)
    assert_equal "Import batch not found", body["error"]
  end

  def test_safe_return_to_blocks_open_redirects
    ["//evil.example/path", '/\evil.example/path'].each do |bad|
      post "/tasks", title: "テストタスク", status: "inbox", return_to: bad
      assert last_response.redirect?
      location = last_response.location
      uri = URI.parse(location)
      assert_equal "/tasks", uri.path
      assert_equal "status=inbox", uri.query
    end
  end

  def test_flash_renders_once_in_layout_and_clears
    post "/tasks", title: "フラッシュ確認タスク", status: "next"
    assert last_response.redirect?

    follow_redirect!
    assert last_response.ok?
    assert_equal 1, last_response.body.scan("rq-flash__text").size
    assert_includes last_response.body, "フラッシュ確認タスク"

    get "/tasks?status=next"
    assert last_response.ok?
    assert_equal 0, last_response.body.scan("rq-flash__text").size
  end

  def test_importer_options_include_extensions_and_sort_order
    options = Importers::Base.options
    assert options.any?
    assert_equal "metric_csv_xlsx", options.first[:key]
    options.each do |opt|
      assert opt.key?(:extensions), "#{opt[:key]} should include :extensions"
      assert_kind_of Array, opt[:extensions]
    end
    metric = options.find { |o| o[:key] == "metric_csv_xlsx" }
    assert_includes metric[:extensions], ".csv"
    doc = options.find { |o| o[:key] == "document_file" }
    assert_includes doc[:extensions], ".pdf"
    log = options.find { |o| o[:key] == "app_log" }
    assert_includes log[:extensions], ".log"
  end

  def test_session_secret_generates_and_persists
    Dir.mktmpdir do |dir|
      path = File.join(dir, ".session_secret")
      first = RuQuery.session_secret!(path)
      assert File.file?(path)
      assert first.bytesize >= 64

      second = RuQuery.session_secret!(path)
      assert_equal first, second
    end
  end

  def test_documents_index_pagination
    35.times do |i|
      Document.create!(
        title: format("資料%02d", i + 1),
        doc_type: "note",
        reference_date: Date.new(2026, 12, 1) + (i % 20),
        body_text: "ページネーション検証用の本文です。"
      )
    end

    get "/documents"
    assert last_response.ok?
    assert_includes last_response.body, "全 35 件（1 / 2 ページ）"
    assert_includes last_response.body, 'aria-label="ページネーション"'
    assert_includes last_response.body, "page=2"

    get "/documents?page=2"
    assert last_response.ok?
    assert_includes last_response.body, "全 35 件（2 / 2 ページ）"
    assert_equal 5, last_response.body.scan(%r{href="/documents/\d+"><strong>資料}).size
  end

  def test_search_pagination_fts5_and_like
    35.times do |i|
      Document.create!(
        title: format("案件レポート %02d", i + 1),
        doc_type: "note",
        reference_date: Date.new(2026, 12, 1) + (i % 20),
        body_text: "alpha_token 案件 ページネーション確認"
      )
    end
    Services::SearchIndex.rebuild!

    # FTS5 パス（3文字以上）
    get "/search", q: "alpha_token"
    assert last_response.ok?
    assert_includes last_response.body, "全 35 件（1 / 2 ページ）"
    assert_includes last_response.body, "page=2"

    get "/search", q: "alpha_token", page: 2
    assert last_response.ok?
    assert_includes last_response.body, "全 35 件（2 / 2 ページ）"
    assert_equal 5, last_response.body.scan("rq-card--tight").size

    # LIKE パス（2文字以下）
    get "/search", q: "案件"
    assert last_response.ok?
    assert_includes last_response.body, "全 35 件（1 / 2 ページ）"

    get "/search", q: "案件", page: 2
    assert last_response.ok?
    assert_includes last_response.body, "全 35 件（2 / 2 ページ）"
    assert_equal 5, last_response.body.scan("rq-card--tight").size

    # 範囲外ページ番号は最終ページに丸められる
    get "/search", q: "alpha_token", page: 99
    assert last_response.ok?
    assert_includes last_response.body, "全 35 件（2 / 2 ページ）"
    assert_equal 5, last_response.body.scan("rq-card--tight").size
  end

  def test_async_import_job_runner_and_fail_interrupted
    csv = "日付,部署,細分類,項目名,金額\n2026-12-01,営業部,新規,A社契約,100000\n2026-12-02,開発部,保守,B社保守,50000\n"
    batch = nil
    Dir.mktmpdir do |dir|
      src = File.join(dir, "async_sales.csv")
      File.write(src, csv, encoding: "UTF-8")
      staged = Services::ImportJobRunner.stage(src, "async_sales.csv")
      importer = Importers::MetricImporter.new(staged, file_name: "async_sales.csv", dataset_name: "非同期テスト")
      batch = Services::ImportJobRunner.start(importer, staged_path: staged)
      assert_equal "pending", batch.status

      Services::ImportJobRunner.wait(batch.id, timeout: 10)
      refute File.exist?(staged), "staged file should be removed after completion"
    end

    get "/api/imports/#{batch.id}/status"
    assert last_response.ok?
    payload = JSON.parse(last_response.body)
    assert_equal "success", payload["status"]
    assert_equal true, payload["finished"]
    assert_equal 2, payload["record_count"]
    assert_equal "/records?batch_id=#{batch.id}", payload["result_url"]
    assert_equal "/miru/?batch_id=#{batch.id}", payload["miru_url"]

    # 異常終了などで残った pending バッチの回復
    stuck = ImportBatch.create!(
      source_type: "metric_csv_xlsx",
      file_name: "stuck.csv",
      file_hash: "stuck_hash",
      status: "pending",
      imported_at: Time.current
    )
    ImportBatch.fail_interrupted!
    stuck.reload
    assert_equal "failed", stuck.status
    assert_includes stuck.error_message, "中断"
  end

  def test_imports_page_shows_progress_and_auto_select_attributes
    ImportBatch.create!(
      source_type: "metric_csv_xlsx",
      file_name: "running.csv",
      file_hash: "running_hash",
      status: "pending",
      imported_at: Time.current
    )

    get "/imports"
    assert last_response.ok?
    assert_includes last_response.body, "data-import-watch="
    assert_includes last_response.body, "data-importer-select"
    assert_includes last_response.body, "data-importer-target=\"#imp-type\""
    assert_includes last_response.body, "data-loading=\"アップロード中…\""
    assert_includes last_response.body, "取り込み中"
    assert_includes last_response.body, 'data-exts=".csv .xlsx"'
  end

  def test_sticky_header_and_back_to_top_button
    get "/"
    assert last_response.ok?
    assert_includes last_response.body, 'id="rq-back-to-top"'

    get "/css/app.css"
    assert last_response.ok?
    assert_includes last_response.body, "position: sticky;"
    assert_includes last_response.body, ".rq-back-to-top"
  end
end
