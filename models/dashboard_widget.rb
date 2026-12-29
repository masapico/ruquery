# frozen_string_literal: true

# ==============================================================================
# models/dashboard_widget.rb
# ------------------------------------------------------------------------------
# トップ画面（/）のカスタマイズ可能なウィジェット設定モデル。
# 6 種類のウィジェット（最近の取り込みデータ・KPI 指標・GTD タスク・進行中プロジェクト・
# ピン留め Miru グラフ・最近の資料）を config (JSON) で柔軟に構成します。
# ==============================================================================

class DashboardWidget < ActiveRecord::Base
  WIDGET_TYPES = %w[
    recent_imports
    kpi_metric
    tasks_list
    topics_summary
    pinned_snapshot
    recent_documents
  ].freeze

  TYPE_LABELS = {
    "recent_imports" => "最近の取り込みデータ",
    "kpi_metric" => "KPI 指標カード",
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
        title: "最近の取り込みデータ",
        widget_type: "recent_imports",
        width: "full",
        position: 1,
        config: { "limit" => 6 }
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
    preset = cfg["preset"].presence || "30d"
    anchor = relation.maximum(:recorded_on) || Date.today
    min_date = relation.minimum(:recorded_on) || (anchor - 29)

    to_date = anchor
    from_date = case preset
                when "30d" then anchor - 29
                when "90d" then anchor - 89
                when "1y"  then (anchor << 12) + 1
                when "all" then min_date
                else anchor - 29
                end
    from_date, to_date = to_date, from_date if from_date > to_date

    scoped = relation.in_period(from_date, to_date)
    count = scoped.count
    total = scoped.sum(:amount).to_f.round(2)
    average = count.positive? ? (total / count).round(2) : 0.0

    span_days = (to_date - from_date).to_i + 1
    prev_to = from_date - 1
    prev_from = prev_to - span_days + 1
    prev_total = relation.in_period(prev_from, prev_to).sum(:amount).to_f.round(2)
    diff_rate = prev_total.zero? ? nil : (((total - prev_total) / prev_total) * 100.0).round(1)

    kind = cfg["metric_kind"].presence || "sum"
    main_value, unit = case kind
                       when "count" then [count, "件"]
                       when "avg"   then [average, "（平均）"]
                       else [total, ""]
                       end

    {
      main_value: main_value,
      unit: unit,
      count: count,
      total: total,
      average: average,
      diff_rate: diff_rate,
      from: from_date.iso8601,
      to: to_date.iso8601
    }
  end

  def resolved_imports
    limit = cfg["limit"].blank? ? 6 : [[cfg["limit"].to_i, 1].max, 20].min
    rel = ImportBatch.succeeded.recent
    rel = rel.where(source_type: cfg["source_type"]) if cfg["source_type"].present?
    rel.limit(limit)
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
