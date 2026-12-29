# frozen_string_literal: true

require_relative "test_helper"

class LogsTest < Minitest::Test
  include Rack::Test::Methods
  include RuQueryTestHelper

  def app
    RuQueryApp
  end

  def with_tempfile(content, ext = ".log")
    file = Tempfile.new(["ruquery_log_test", ext])
    file.write(content)
    file.flush
    file.rewind
    yield file
  ensure
    file&.close
    file&.unlink
  end

  # --- 1. Services::LogParser & Importers::LogImporter ---

  def test_auto_parser_handles_standard_jsonl_access_and_multiline_stacktrace
    log_text = <<~LOG
      2026-12-29 10:00:05 [INFO] auth: Login succeeded user_id=42 ip=10.0.0.1
      2026-12-29 10:05:12 [ERROR] billing: Payment gateway timeout retry=3
        from /app/billing.rb:45:in `charge'
        from /app/worker.rb:12:in `run'
      {"timestamp":"2026-12-29T10:15:00+09:00","level":"WARN","service":"worker","message":"Slow query","duration_ms":850}
      127.0.0.1 - - [29/Dec/2026:10:20:00 +0900] "GET /api/orders HTTP/1.1" 500 512
      127.0.0.1 - - [29/Dec/2026:10:21:00 +0900] "GET /health HTTP/1.1" 200 128
    LOG

    batch = nil
    with_tempfile(log_text, ".log") do |f|
      batch = Importers::LogImporter.new(f.path, file_name: "mixed.log").run!
    end

    assert batch.success?
    assert_equal 5, batch.record_count
    assert_equal 5, LogEntry.count

    entries = LogEntry.chronological.to_a
    # 1: 標準テキスト + key=value 抽出
    assert_equal "INFO", entries[0].level
    assert_equal "auth", entries[0].component
    assert_equal({ "user_id" => "42", "ip" => "10.0.0.1" }, entries[0].context_hash)

    # 2: 複数行スタックトレースが直前エントリへ結合されている
    assert_equal "ERROR", entries[1].level
    assert entries[1].multiline?
    assert_includes entries[1].message, "billing.rb:45"

    # 3: JSON Lines
    assert_equal "WARN", entries[2].level
    assert_equal "worker", entries[2].component
    assert_equal 850, entries[2].context_hash["duration_ms"]

    # 4 & 5: Apache/Nginx アクセスログ (500 -> ERROR, 200 -> INFO)
    assert_equal "ERROR", entries[3].level
    assert_equal 500, entries[3].context_hash["status"]
    assert_equal "INFO", entries[4].level
    assert_equal 200, entries[4].context_hash["status"]

    # 二重取り込み防止
    assert_raises(Importers::DuplicateImportError) do
      with_tempfile(log_text, ".log") do |f|
        Importers::LogImporter.new(f.path, file_name: "mixed.log").run!
      end
    end

    # FTS5 横断検索でヒットし、バッチ削除でログと FTS5 が一括ロールバックされる
    found = Services::SearchIndex.search("Payment gateway", types: ["LogEntry"])
    assert_equal 1, found[:results].size
    assert_equal "/logs?highlight=#{entries[1].id}", found[:results].first[:url]

    batch.destroy!
    assert_equal 0, LogEntry.count
    after_delete = Services::SearchIndex.search("Payment gateway", types: ["LogEntry"])
    assert_empty after_delete[:results]
  end

  def test_csv_tsv_parser_with_japanese_windows_event_log_headers
    csv_text = <<~CSV
      レベル,日付と時刻,ソース,イベント ID,内容
      エラー,2026/12/29 14:10:00,AppService,1001,サービスが予期せず終了しました
      警告,2026/12/29 14:12:00,DiskMonitor,2004,空き容量が 10% 未満です
      情報,2026/12/29 14:15:00,AppService,1000,サービスを再起動しました
    CSV

    res = Services::LogParser.new(parser_type: "csv_tsv").parse_text(csv_text)
    assert_nil res[:error]
    assert_equal 3, res[:entries].size
    assert_equal %w[ERROR WARN INFO], res[:entries].map { |e| e[:level] }
    assert_equal "AppService", res[:entries][0][:component]
    assert_equal "1001", res[:entries][0][:context]["イベント ID"]
  end

  def test_custom_regex_parser_and_saved_log_format
    pattern = '^(?<time>\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2})\s+\|(?<level>\w+)\|\s+(?<component>\w+)\s+#(?<job_id>\d+)\s+(?<message>.*)$'
    fmt = LogFormat.create!(name: "独自バッチログ", parser_type: "regex", pattern: pattern, options: { "multiline" => true })
    assert fmt.persisted?

    raw = <<~LOG
      2026/12/29 09:00:01 |ERROR| batch_calc #777 集計に失敗しました
        Detail: division by zero
      2026/12/29 09:05:00 |INFO| batch_calc #778 リトライ成功
    LOG

    res = Services::LogParser.new(**fmt.to_parser_config).parse_text(raw)
    assert_equal 2, res[:entries].size
    assert_equal "ERROR", res[:entries][0][:level]
    assert_equal "777", res[:entries][0][:context]["job_id"]
    assert_includes res[:entries][0][:message], "division by zero"

    # 不正な正規表現はバリデーションエラー
    bad = LogFormat.new(name: "broken", parser_type: "regex", pattern: "(?<unclosed")
    refute bad.valid?
  end

  def test_field_regex_parser_and_profile_save
    raw = <<~LOG
      2026/12/29 15:10:00 [エラー] svc=order_api 注文登録に失敗しました code=E501
        at order_api.rb:120
      2026/12/29 15:11:00 [情報] svc=order_api 正常終了
    LOG

    fmt = LogFormat.create!(
      name: "注文API項目別ログ",
      parser_type: "field_regex",
      options: {
        "time_regex" => '\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2}',
        "level_regex" => '\[(エラー|警告|情報)\]',
        "component_regex" => 'svc=(\S+)',
        "multiline" => true
      }
    )
    assert fmt.persisted?

    res = Services::LogParser.new(**fmt.to_parser_config).parse_text(raw)
    assert_nil res[:error]
    assert_equal 2, res[:entries].size
    assert_equal "ERROR", res[:entries][0][:level]
    assert_equal "order_api", res[:entries][0][:component]
    assert_includes res[:entries][0][:message], "注文登録に失敗しました"
    assert_includes res[:entries][0][:message], "order_api.rb:120"
    assert_equal "E501", res[:entries][0][:context]["code"]
    assert_equal "INFO", res[:entries][1][:level]

    # /api/logs/preview でも同様に動作すること
    post "/api/logs/preview",
         JSON.generate(
           sample_text: raw,
           parser_type: "field_regex",
           options: fmt.opts
         ),
         { "CONTENT_TYPE" => "application/json" }
    assert_equal 200, last_response.status
    body = JSON.parse(last_response.body)
    assert_equal 2, body["entries"].size
    assert_equal "ERROR", body["entries"][0]["level"]
    assert_equal "order_api", body["entries"][0]["component"]
  end

  # --- 2. Services::LogAggregator ---

  def test_log_aggregator_fills_missing_hours_and_computes_error_rate
    batch = ImportBatch.create!(source_type: "app_log", file_name: "a.log", file_hash: "h1", status: "success", record_count: 3)
    LogEntry.create!(import_batch: batch, occurred_at: Time.new(2026, 12, 29, 10, 5, 0), level: "INFO", component: "api", message: "ok")
    LogEntry.create!(import_batch: batch, occurred_at: Time.new(2026, 12, 29, 12, 10, 0), level: "ERROR", component: "api", message: "boom")
    LogEntry.create!(import_batch: batch, occurred_at: Time.new(2026, 12, 29, 12, 20, 0), level: "WARN", component: "api", message: "slow")

    agg = Services::LogAggregator.new(LogEntry.all, granularity: "hour").call
    # 10時・11時(0埋め)・12時の 3 バケット
    assert_equal 3, agg[:buckets].size
    assert_equal 3, agg[:summary][:total_count]
    assert_equal 1, agg[:summary][:error_count]
    assert_equal 1, agg[:summary][:warn_count]
    assert_equal 33.3, agg[:summary][:error_rate]

    err_ds = agg[:datasets].find { |d| d[:level] == "ERROR" }
    assert_equal [0, 0, 1], err_ds[:data]

    # 10秒・1分粒度の集計（狭い期間ではそのまま適用）
    narrow_batch = ImportBatch.create!(source_type: "app_log", file_name: "b.log", file_hash: "h1b", status: "success", record_count: 2)
    LogEntry.create!(import_batch: narrow_batch, occurred_at: Time.new(2026, 12, 29, 14, 0, 2), level: "ERROR", component: "api", message: "e1")
    LogEntry.create!(import_batch: narrow_batch, occurred_at: Time.new(2026, 12, 29, 14, 0, 25), level: "ERROR", component: "api", message: "e2")

    agg_10s = Services::LogAggregator.new(LogEntry.by_batch(narrow_batch.id), granularity: "10sec").call
    assert_equal "10sec", agg_10s[:granularity]
    # 14:00:00, 14:00:10 (0埋め), 14:00:20 の 3 バケット
    assert_equal 3, agg_10s[:buckets].size
    assert_equal [1, 0, 1], agg_10s[:datasets].first[:data]

    # 2時間超の範囲で 10sec 指定時は安全に 1min へ自動フォールバックし、requested_granularity を保持
    agg_fallback = Services::LogAggregator.new(LogEntry.by_batch(batch.id), granularity: "10sec").call
    assert_equal "10sec", agg_fallback[:requested_granularity]
    assert_equal "1min", agg_fallback[:granularity]

    # グラフの棒クリック（バケットの from / to でそのまま絞り込み）で FATAL がタイムゾーンズレせず取得できること
    fatal_log = "2026-12-29 14:05:12 [FATAL] billing: Pool exhausted\n"
    fatal_batch = nil
    with_tempfile(fatal_log, ".log") do |f|
      fatal_batch = Importers::LogImporter.new(f.path, file_name: "fatal.log").run!
    end

    agg_hour = Services::LogAggregator.new(LogEntry.by_batch(fatal_batch.id), granularity: "hour").call
    bucket = agg_hour[:buckets].first
    assert_equal "2026-12-29T14:00:00", bucket[:from]
    assert_equal "2026-12-29T14:59:59", bucket[:to]

    get "/logs", batch_id: fatal_batch.id, from: bucket[:from], to: bucket[:to], granularity: "5min"
    assert_equal 200, last_response.status
    assert_includes last_response.body, "Pool exhausted"
    assert_includes last_response.body, "14:05:12"
  end

  # --- 3. Routes & APIs ---

  def test_preview_api_and_logs_import_route_with_profile_save
    sample = "2026/12/29 11:00:00 [ERROR] mailer: SMTP refused\n"
    post "/api/logs/preview",
         JSON.generate(sample_text: sample, parser_type: "auto"),
         { "CONTENT_TYPE" => "application/json" }
    assert_equal 200, last_response.status
    body = JSON.parse(last_response.body)
    assert_equal 1, body["entries"].size
    assert_equal "ERROR", body["entries"][0]["level"]
    assert_equal "mailer", body["entries"][0]["component"]

    # /logs/import からカスタム正規表現＋プロファイル保存付きで取り込み
    pattern = '^(?<time>\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2})\s+\[(?<level>\w+)\]\s+(?<component>[^:]+):\s*(?<message>.*)$'
    with_tempfile(sample, ".log") do |f|
      uploaded = Rack::Test::UploadedFile.new(f.path, "text/plain", false, original_filename: "mailer.log")
      post "/logs/import",
           file: uploaded,
           parser_type: "regex",
           pattern: pattern,
           multiline: "1",
           save_format_name: "メーラーログ"
    end
    assert_equal 302, last_response.status
    assert_equal 1, LogEntry.count
    assert LogFormat.exists?(name: "メーラーログ")
  end

  def test_logs_viewer_apis_export_search_and_topic_integration
    batch = ImportBatch.create!(source_type: "app_log", file_name: "prod.log", file_hash: "h2", status: "success", record_count: 2)
    e1 = LogEntry.create!(import_batch: batch, occurred_at: Time.new(2026, 12, 29, 14, 15, 0), level: "ERROR", component: "checkout", message: "CreditCardDeclined error_code=E99", context: { "error_code" => "E99" })
    LogEntry.create!(import_batch: batch, occurred_at: Time.new(2026, 12, 29, 14, 30, 0), level: "INFO", component: "checkout", message: "Healthcheck OK")

    # /logs 画面
    get "/logs", level: "error_up", highlight: e1.id
    assert_equal 200, last_response.status
    assert_includes last_response.body, "CreditCardDeclined"
    refute_includes last_response.body, "Healthcheck OK"

    # /api/logs/timeseries
    get "/api/logs/timeseries", batch_id: batch.id
    assert_equal 200, last_response.status
    ts = JSON.parse(last_response.body)
    assert_equal 2, ts["summary"]["total_count"]

    # /api/logs.json (Miru 連携用)
    get "/api/logs.json", level: "ERROR"
    assert_equal 200, last_response.status
    miru_rows = JSON.parse(last_response.body)
    assert_equal 1, miru_rows.size
    assert_equal "E99", miru_rows[0]["error_code"]

    # /logs/export.csv
    get "/logs/export.csv", batch_id: batch.id
    assert_equal 200, last_response.status
    assert_includes last_response.body.force_encoding("UTF-8"), "CreditCardDeclined"

    # /search 横断検索
    get "/search", q: "CreditCardDeclined", type: "LogEntry"
    assert_equal 200, last_response.status
    assert_includes last_response.body, "/logs?highlight=#{e1.id}"

    # Topic へのログバッチ紐づけ＆詳細表示
    topic = Topic.create!(title: "決済エラー調査", status: "active")
    topic.attach!(batch)
    get "/topics/#{topic.id}"
    assert_equal 200, last_response.status
    assert_includes last_response.body, "prod.log"
    assert_includes last_response.body, "/logs?batch_id=#{batch.id}"
  end
end
