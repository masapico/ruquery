# frozen_string_literal: true

# ==============================================================================
# models/log_entry.rb
# ------------------------------------------------------------------------------
# Phase 4 のログ解析＆検索ビューアの中核モデル（テーブル: log_entries）。
# Web 画面からも IRB コンソールからも同じ scope チェーンで快適に分析できます。
#
# IRB 利用例:
#   LogEntry.by_level("error_up").by_component("auth").in_period("2026-12-29", "2026-12-29").count
# ==============================================================================

require "time"

class LogEntry < ActiveRecord::Base
  LEVELS = %w[FATAL ERROR WARN INFO DEBUG UNKNOWN].freeze
  ERROR_LEVELS = %w[FATAL ERROR].freeze
  WARN_UP_LEVELS = %w[FATAL ERROR WARN].freeze

  belongs_to :import_batch

  serialize :context, coder: JSON

  validates :occurred_at, presence: true
  validates :level, inclusion: { in: LEVELS }

  after_commit :sync_search_index, on: %i[create update]
  after_commit :remove_from_search_index, on: :destroy

  scope :recent, -> { order(occurred_at: :desc, id: :desc) }
  scope :chronological, -> { order(occurred_at: :asc, id: :asc) }

  scope :by_level, ->(level) {
    val = level.to_s.strip
    return all if val.empty?

    case val.downcase
    when "error_up"
      where(level: ERROR_LEVELS)
    when "warn_up"
      where(level: WARN_UP_LEVELS)
    else
      where(level: val.upcase)
    end
  }

  scope :by_component, ->(comp) { comp.present? ? where(component: comp) : all }
  scope :by_batch, ->(batch_id) { batch_id.to_i.positive? ? where(import_batch_id: batch_id.to_i) : all }

  scope :in_period, ->(from = nil, to = nil) {
    if from.is_a?(Range)
      to = from.end
      from = from.begin
    end

    rel = all
    if from.present?
      t_from = LogEntry.parse_boundary_time(from, end_of_day: false)
      rel = rel.where("occurred_at >= ?", t_from) if t_from
    end
    if to.present?
      t_to = LogEntry.parse_boundary_time(to, end_of_day: true)
      rel = rel.where("occurred_at <= ?", t_to) if t_to
    end
    rel
  }

  scope :search, ->(query) {
    return all if query.blank?

    pattern = "%#{sanitize_sql_like(query.to_s.strip)}%"
    where(
      "message LIKE :q OR component LIKE :q OR context LIKE :q OR level LIKE :q",
      q: pattern
    )
  }

  def self.components
    where.not(component: "").distinct.order(:component).pluck(:component)
  end

  def self.filter(params = {})
    p = params.transform_keys(&:to_sym)
    all
      .by_level(p[:level])
      .by_component(p[:component])
      .by_batch(p[:batch_id])
      .in_period(p[:from], p[:to])
      .search(p[:q])
  end

  # 日付のみ ("2026-12-29") や datetime-local ("2026-12-29T10:00")、ISO8601 を柔軟にローカル Time へ変換
  def self.parse_boundary_time(value, end_of_day: false)
    return value.getlocal if value.is_a?(Time)
    return value.to_time.getlocal if value.is_a?(Date) && !value.is_a?(DateTime)

    str = value.to_s.strip
    return nil if str.empty?

    if /\A\d{4}[-\/]\d{2}[-\/]\d{2}\z/.match?(str)
      d = Date.parse(str.tr("/", "-"))
      end_of_day ? Time.local(d.year, d.month, d.day, 23, 59, 59, 999_999) : Time.local(d.year, d.month, d.day, 0, 0, 0)
    elsif /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}\z/.match?(str)
      t = Time.parse(end_of_day ? "#{str}:59" : "#{str}:00").getlocal
      end_of_day ? Time.local(t.year, t.month, t.day, t.hour, t.min, 59, 999_999) : t
    else
      t = Time.parse(str).getlocal
      # 秒単位の終了指定（例: 14:59:59）でミリ秒付きログを取りこぼさないよう .999999 まで含める
      if end_of_day && !str.include?(".")
        Time.local(t.year, t.month, t.day, t.hour, t.min, t.sec, 999_999)
      else
        t
      end
    end
  rescue ArgumentError, Date::Error
    nil
  end

  def first_line
    message.to_s.lines.first.to_s.strip
  end

  def multiline?
    message.to_s.include?("\n")
  end

  def context_hash
    context.is_a?(Hash) ? context : {}
  end

  private

  def sync_search_index
    Services::SearchIndex.upsert!(self)
  end

  def remove_from_search_index
    Services::SearchIndex.remove!("LogEntry", id)
  end
end
