# frozen_string_literal: true

# ==============================================================================
# models/dashboard_widget.rb
# ------------------------------------------------------------------------------
# トップ画面（/）のカスタマイズ可能なウィジェット設定モデル。
# 6 種類のウィジェット（KPI 指標・時系列グラフ・GTD タスク・進行中プロジェクト・
# ピン留め Miru グラフ・最近の資料）を config (JSON) で柔軟に構成します。
# ==============================================================================

class DashboardWidget < ActiveRecord::Base
  WIDGET_TYPES = %w[
    kpi_metric
    timeseries_chart
    tasks_list
    topics_summary
    pinned_snapshot
    recent_documents
  ].freeze

  TYPE_LABELS = {
    "kpi_metric" => "KPI 指標カード",
    "timeseries_chart" => "時系列グラフ",
    "tasks_list" => "GTD タスク一覧",
    "topics_summary" => "進行中プロジェクト",
    "pinned_snapshot" => "ピン留めグラフ (Miru)",
    "recent_documents" => "最近の資料・メモ"
  }.freeze

  WIDTHS = %w[half full].freeze

  serialize :config, coder: JSON

  before_create :assign_default_position

  validates :title, presence: true
  validates :widget_type, inclusion: { in: WIDGET_TYPES }
  validates :width, inclusion: { in: WIDTHS }

  scope :ordered, -> { order(position: :asc, id: :asc) }

  def self.seed_defaults!
    return if exists?

    defaults = [
      {
        title: "時系列トレンド（全体・直近3ヶ月）",
        widget_type: "timeseries_chart",
        width: "full",
        position: 1,
        config: { "granularity" => "day", "preset" => "90d", "moving_average" => "1" }
      },
      {
        title: "Next タスク",
        widget_type: "tasks_list",
        width: "half",
        position: 2,
        config: { "status" => "next", "limit" => 6 }
      },
      {
        title: "進行中プロジェクト",
        widget_type: "topics_summary",
        width: "half",
        position: 3,
        config: { "limit" => 5 }
      },
      {
        title: "最近の資料・メモ",
        widget_type: "recent_documents",
        width: "half",
        position: 4,
        config: { "limit" => 5 }
      }
    ]
    defaults.each { |attrs| create!(attrs) }
  end

  def cfg
    config.is_a?(Hash) ? config : {}
  end

  def type_label
    TYPE_LABELS[widget_type] || widget_type
  end

  def full_width?
    width == "full"
  end

  def toggle_width!
    update!(width: full_width? ? "half" : "full")
  end

  def move!(direction)
    siblings = DashboardWidget.ordered.to_a
    idx = siblings.index { |w| w.id == id }
    return false if idx.nil?

    target_idx = direction.to_s == "up" ? idx - 1 : idx + 1
    return false if target_idx.negative? || target_idx >= siblings.size

    siblings[idx], siblings[target_idx] = siblings[target_idx], siblings[idx]
    ActiveRecord::Base.transaction do
      siblings.each_with_index { |w, i| w.update_column(:position, i + 1) }
    end
    reload
    true
  end

  # --- 各ウィジェット用のデータ解決メソッド ---

  def kpi_data
    relation = Metric.dataset(cfg["dataset"]).by_category(cfg["category"])
    agg = Services::TimeSeriesAggregator.new(
      relation,
      granularity: "day",
      preset: cfg["preset"].presence || "30d"
    ).call

    summary = agg[:summary]
    kind = cfg["metric_kind"].presence || "sum"
    main_value, unit = case kind
                       when "count" then [summary[:total_count], "件"]
                       when "avg"   then [summary[:average_amount], "（平均）"]
                       else [summary[:total_amount], ""]
                       end

    {
      main_value: main_value,
      unit: unit,
      count: summary[:total_count],
      total: summary[:total_amount],
      average: summary[:average_amount],
      diff_rate: summary[:diff_rate],
      from: agg[:from],
      to: agg[:to]
    }
  end

  def timeseries_query_params
    {
      dataset: cfg["dataset"].presence,
      category: cfg["category"].presence,
      granularity: cfg["granularity"].presence || "day",
      preset: cfg["preset"].presence || "90d",
      stacked: cfg["stacked"] == "1" ? "1" : nil,
      moving_average: cfg["moving_average"] == "1" ? "1" : nil,
      compare_prev_year: cfg["compare_prev_year"] == "1" ? "1" : nil
    }.compact
  end

  def resolved_tasks
    limit = [[cfg["limit"].to_i, 1].max, 20].min
    limit = 6 if cfg["limit"].blank?
    status = cfg["status"].presence || "next"
    Task.by_status(status)
        .by_topic(cfg["topic_id"].presence)
        .includes(:topic, :document, :miru_snapshot)
        .ordered
        .limit(limit)
  end

  def resolved_topics
    limit = [[cfg["limit"].to_i, 1].max, 20].min
    limit = 5 if cfg["limit"].blank?
    Topic.active.recent.limit(limit)
  end

  def resolved_snapshot
    return nil if cfg["snapshot_id"].blank?

    MiruSnapshot.find_by(id: cfg["snapshot_id"])
  end

  def resolved_documents
    limit = [[cfg["limit"].to_i, 1].max, 20].min
    limit = 5 if cfg["limit"].blank?
    Document.recent
            .by_type(cfg["doc_type"].presence)
            .by_tag(cfg["tag"].presence)
            .limit(limit)
  end

  private

  def assign_default_position
    return if position.to_i.positive?

    self.position = (DashboardWidget.maximum(:position) || 0) + 1
  end
end
