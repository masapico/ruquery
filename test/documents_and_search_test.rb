# frozen_string_literal: true

require_relative "test_helper"

class DocumentsAndSearchTest < Minitest::Test
  include Rack::Test::Methods
  include RuQueryTestHelper

  def app
    RuQueryApp
  end

  def sample_miru_json
    JSON.generate(
      format: "miru-project",
      version: 1,
      savedAt: "2026-10-31T00:00:00.000Z",
      source: { name: "sales.json", size: 100, sha256: nil, columns: %w[日付 金額・数値] },
      data: { encoding: "base64", bytes: Base64.strict_encode64("[]") },
      load: { format: "auto", encoding: "auto", tz: "JST", fyStart: 4 },
      columns: [],
      chart: {
        chartType: "line",
        labels: { title: "10月キャンペーン効果", subtitle: "売上スパイク確認" },
        annotations: [
          { x: 1_792_022_400_000, y: 100_000, axis: "y", text: "大型プロモーション開始", dx: 0, dy: -20 }
        ]
      }
    )
  end

  def test_document_importer_for_markdown_and_xlsx
    Tempfile.create(["meeting_notes", ".md"]) do |f|
      f.write("# 営業定例議事録\n\n大型プロモーションの反響で問い合わせが急増しました。")
      f.flush

      importer = Importers::DocumentImporter.new(
        f.path,
        file_name: "meeting_notes.md",
        title: "10月営業定例議事録",
        reference_date: "2026-10-16",
        tags: "議事録, 営業部"
      )
      batch = importer.run!
      assert_equal "success", batch.status
      assert_equal 1, batch.record_count

      doc = importer.created_document
      assert_equal "md", doc.doc_type
      assert_equal Date.new(2026, 10, 16), doc.reference_date
      assert_includes doc.body_text, "大型プロモーション"
    end

    # Excel (.xlsx) の本文抽出テスト
    pkg = Axlsx::Package.new
    pkg.workbook.add_worksheet(name: "概要") do |sheet|
      sheet.add_row(%w[項目 内容])
      sheet.add_row(["施策名", "秋季キャンペーン資料"])
    end

    Tempfile.create(["report", ".xlsx"]) do |f|
      f.binmode
      f.write(pkg.to_stream.read)
      f.flush

      importer = Importers::DocumentImporter.new(f.path, file_name: "report.xlsx")
      importer.run!
      doc = importer.created_document
      assert_equal "xlsx", doc.doc_type
      assert_includes doc.body_text, "[Sheet: 概要]"
      assert_includes doc.body_text, "秋季キャンペーン資料"
    end
  end

  def test_fts5_cross_search_across_all_models_and_short_query_fallback
    batch = ImportBatch.create!(
      source_type: "metric_csv_xlsx",
      file_name: "sales.csv",
      file_hash: "h1",
      record_count: 1,
      status: "success",
      imported_at: Time.current
    )
    Metric.create!(
      import_batch: batch,
      dataset_name: "売上実績",
      recorded_on: Date.new(2026, 10, 15),
      category: "営業部",
      title: "大型プロモーション関連受注",
      amount: 500_000
    )
    MiruSnapshot.create!(
      title: "10月キャンペーン効果",
      source_dataset: "売上実績",
      miru_json: sample_miru_json
    )
    doc = Document.create!(
      title: "キャンペーン振り返りメモ",
      doc_type: "note",
      reference_date: Date.new(2026, 10, 20),
      tags: "振り返り",
      body_text: "大型プロモーション開始後に新規問い合わせが倍増。"
    )

    # 3 文字以上: FTS5 trigram 検索で全 3 種別がヒットすること
    res = Services::SearchIndex.search("大型プロモーション")
    types = res[:results].map { |r| r[:item_type] }.sort
    assert_equal %w[Document Metric MiruSnapshot], types
    assert_equal 1, res[:counts]["Document"]
    assert_equal 1, res[:counts]["MiruSnapshot"]
    assert_equal 1, res[:counts]["Metric"]

    # 2 文字の短い検索語（「売上」）でもフォールバックでヒットすること
    short_res = Services::SearchIndex.search("売上")
    assert short_res[:results].size >= 2

    # 削除すると検索インデックスからも消えること
    doc.destroy!
    after_delete = Services::SearchIndex.search("大型プロモーション")
    assert_equal 0, after_delete[:counts]["Document"].to_i
  end

  def test_documents_and_search_routes
    post "/documents/notes",
         title: "障害対応メモ",
         reference_date: "2026-11-05",
         tags: "障害, 運用",
         body_text: "タイムアウト多発のため接続プールを増強。"
    assert last_response.redirect?
    doc = Document.last
    assert_equal "障害対応メモ", doc.title

    get "/documents/#{doc.id}"
    assert last_response.ok?
    assert_includes last_response.body, "タイムアウト多発"

    get "/search", q: "タイムアウト"
    assert last_response.ok?
    assert_includes last_response.body, "障害対応メモ"
    assert_includes last_response.body, "<mark>タイムアウト</mark>"

    post "/search/rebuild", q: "タイムアウト"
    assert last_response.redirect?
  end

  def test_document_importer_handles_ascii_8bit_japanese_filename
    Tempfile.create(["doc", ".md"]) do |f|
      f.write("日本語の本文テキスト")
      f.flush

      ascii_8bit_name = "資料テスト.md".b
      importer = Importers::DocumentImporter.new(f.path, file_name: ascii_8bit_name)
      importer.run!

      doc = importer.created_document
      assert_equal "資料テスト", doc.title
      assert_equal Encoding::UTF_8, doc.title.encoding
      assert_equal "資料テスト.md", doc.file_path
      assert doc.stored_file?

      # /documents/:id/raw で原本を配信できること
      get "/documents/#{doc.id}/raw"
      assert last_response.ok?
      assert_includes last_response.body.force_encoding(Encoding::UTF_8), "日本語の本文テキスト"

      # 削除時に保管ファイルと空になった ImportBatch もクリーンアップされ、再取り込みできること
      stored_path = doc.stored_file_full_path
      assert File.exist?(stored_path)
      doc.destroy!
      refute File.exist?(stored_path)

      reimporter = Importers::DocumentImporter.new(f.path, file_name: ascii_8bit_name)
      reimporter.run!
      assert reimporter.created_document.persisted?
      reimporter.created_document.destroy!
    end
  end

  def test_document_page_parsing_compacting_and_in_doc_search
    raw_pdf_text = <<~TEXT
      --- Page 1 ---
          表紙タイトル



          令和8年 ガイドライン

      --- Page 2 ---
          第2章 生成AIの調達基準
          プロンプト管理とガバナンスの対応

          事項について記載。
    TEXT

    doc = Document.create!(
      title: "ガイドライン",
      doc_type: "pdf",
      body_text: raw_pdf_text
    )

    compact_pages = doc.parsed_pages(compact: true)
    assert_equal 2, compact_pages.size
    assert_equal 1, compact_pages[0][:number]
    assert_equal "表紙タイトル\n\n令和8年 ガイドライン", compact_pages[0][:text]
    assert_includes compact_pages[1][:text], "対応事項について記載。"

    # 改行をまたいだ語句（「対応事項」）も FTS5 横断検索でヒットすること
    fts_res = Services::SearchIndex.search("対応事項")
    assert_equal 1, fts_res[:counts]["Document"]

    get "/documents/#{doc.id}", q: "対応事項"
    assert last_response.ok?
    pane = last_response.body[/<div id="doc-pane-text".*?<\/div>\s*<details/m]
    assert_includes pane, "Page 2"
    assert_includes pane, "<mark>対応事項</mark>"
    refute_includes pane, "表紙タイトル"
  end

  def test_highlight_terms_is_case_insensitive_and_safe_for_html_entities
    doc = Document.create!(
      title: "生成AIガイド",
      doc_type: "note",
      body_text: "生成AIとR&Dガイドライン <v1>（amp検証含む）"
    )

    get "/search", q: "ai"
    assert last_response.ok?
    assert_includes last_response.body, "<mark>AI</mark>"

    get "/documents/#{doc.id}", q: "ai"
    assert last_response.ok?
    pane = last_response.body[/<div id="doc-pane-text".*?<\/div>\s*<details/m]
    assert_includes pane, "<mark>AI</mark>"
    assert_includes pane, "R&amp;D"
    assert_includes pane, "&lt;v1&gt;"

    get "/documents/#{doc.id}", q: "amp"
    assert last_response.ok?
    pane = last_response.body[/<div id="doc-pane-text".*?<\/div>\s*<details/m]
    assert_includes pane, "R&amp;D"
    assert_includes pane, "（<mark>amp</mark>検証含む）"
    refute_includes pane, "R&<mark>amp</mark>;D"
  end
end
