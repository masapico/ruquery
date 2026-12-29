# frozen_string_literal: true

require_relative "test_helper"

class DashboardWidgetsTest < Minitest::Test
  include Rack::Test::Methods
  include RuQueryTestHelper

  def app
    RuQueryApp
  end

  def sample_miru_json
    JSON.generate(
      format: "miru-project",
      version: 1,
      savedAt: "2026-12-01T00:00:00.000Z",
      source: { name: "sales.json", size: 50, sha256: nil, columns: %w[日付 金額・数値] },
      data: { encoding: "base64", bytes: Base64.strict_encode64("[]") },
      load: { format: "auto", encoding: "auto", tz: "JST", fyStart: 4 },
      columns: [],
      chart: {
        chartType: "line",
        labels: { title: "ピン留めグラフ" },
        annotations: [{ x: 1, y: 10, axis: "y", text: "注目スパイク", dx: 0, dy: 0 }]
      }
    )
  end

  def test_default_widgets_seed_on_first_visit_and_recent_imports_link_to_miru
    assert_equal 0, DashboardWidget.count
    batch = ImportBatch.create!(
      source_type: "metric_csv_xlsx",
      file_name: "recent_sales.csv",
      file_hash: "recent_hash",
      record_count: 3,
      status: "success",
      imported_at: Time.current
    )

    get "/"
    assert last_response.ok?
    assert_equal 4, DashboardWidget.count
    assert_includes DashboardWidget.ordered.pluck(:widget_type), "recent_imports"
    assert_includes last_response.body, "最近の取り込みデータ"
    assert_includes last_response.body, "recent_sales.csv"
    assert_includes last_response.body, "/miru/?batch_id=#{batch.id}"
    assert_includes last_response.body, "Next タスク"

    get "/explorer"
    assert_equal 404, last_response.status
  end

  def test_create_render_reorder_toggle_width_and_delete_all_widget_types
    batch = ImportBatch.create!(
      source_type: "metric_csv_xlsx",
      file_name: "m.csv",
      file_hash: "w1",
      record_count: 1,
      status: "success",
      imported_at: Time.current
    )
    Metric.create!(
      import_batch: batch,
      dataset_name: "売上実績",
      recorded_on: Date.new(2026, 11, 20),
      category: "営業部",
      title: "前月契約",
      amount: 160_000
    )
    Metric.create!(
      import_batch: batch,
      dataset_name: "売上実績",
      recorded_on: Date.new(2026, 12, 20),
      category: "営業部",
      title: "大型契約",
      amount: 320_000
    )
    topic = Topic.create!(title: "重要案件")
    Task.create!(title: "確認タスク", status: "next", topic: topic)
    doc = Document.create!(title: "会議メモ", doc_type: "note", reference_date: Date.new(2026, 12, 25), body_text: "要点")
    snap = MiruSnapshot.create!(title: "ピン留めグラフ", source_dataset: "売上実績", miru_json: sample_miru_json)

    # KPI ウィジェット作成
    post "/widgets",
         title: "営業部 売上KPI",
         widget_type: "kpi_metric",
         width: "half",
         cfg_dataset: "売上実績",
         cfg_category: "営業部",
         cfg_preset: "30d",
         cfg_metric_kind: "sum"
    assert last_response.redirect?
    kpi_w = DashboardWidget.last

    # ピン留めスナップショットウィジェット作成
    post "/widgets",
         title: "注目スナップショット",
         widget_type: "pinned_snapshot",
         width: "half",
         cfg_snapshot_id: snap.id
    assert last_response.redirect?
    snap_w = DashboardWidget.last

    # ダッシュボードに両方描画されること（KPI は前期比 +100% と Miru 分析リンク付き）
    get "/"
    assert last_response.ok?
    assert_includes last_response.body, "営業部 売上KPI"
    assert_includes last_response.body, "320,000"
    assert_includes last_response.body, "+100.0%"
    assert_includes last_response.body, "Miru で分析 →"
    assert_includes last_response.body, "注目スナップショット"
    assert_includes last_response.body, "注目スパイク"

    # 幅切替（half -> full）
    post "/widgets/#{kpi_w.id}/toggle_width"
    assert last_response.redirect?
    assert_equal "full", kpi_w.reload.width

    # 順序移動（snap_w を上へ）
    post "/widgets/#{snap_w.id}/move", direction: "up"
    assert last_response.redirect?
    assert_equal [snap_w.id, kpi_w.id], DashboardWidget.ordered.pluck(:id)

    # 編集フォームと更新
    get "/widgets/#{kpi_w.id}/edit"
    assert last_response.ok?
    post "/widgets/#{kpi_w.id}/update",
         title: "営業部 売上KPI（改）",
         widget_type: "kpi_metric",
         width: "half",
         cfg_dataset: "売上実績",
         cfg_preset: "90d",
         cfg_metric_kind: "count"
    assert last_response.redirect?
    assert_equal "営業部 売上KPI（改）", kpi_w.reload.title

    # 削除
    post "/widgets/#{snap_w.id}/delete"
    assert last_response.redirect?
    assert_equal 1, DashboardWidget.count
    assert_equal doc.id, Document.last.id
  end
end
