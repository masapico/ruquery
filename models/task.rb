# frozen_string_literal: true

# ==============================================================================
# models/task.rb
# ------------------------------------------------------------------------------
# 軽量 GTD タスクモデル（テーブル: tasks）。
# 1 テーブル・5 ステータス（inbox / next / waiting / someday / done）のシンプル構成で、
# プロジェクト（Topic）・資料（Document）・グラフ（MiruSnapshot）へ任意紐づけできます。
# ==============================================================================

class Task < ActiveRecord::Base
  STATUSES = %w[inbox next waiting someday done].freeze
  STATUS_LABELS = {
    "inbox" => "Inbox（未整理）",
    "next" => "Next（次アクション）",
    "waiting" => "Waiting（連絡待ち）",
    "someday" => "Someday（いつか）",
    "done" => "Done（完了）"
  }.freeze

  belongs_to :topic, optional: true
  belongs_to :document, optional: true
  belongs_to :miru_snapshot, optional: true

  before_create :assign_default_position
  before_save :sync_completed_at

  validates :title, presence: true
  validates :status, inclusion: { in: STATUSES }

  after_commit :sync_search_index, on: %i[create update]
  after_commit :remove_from_search_index, on: :destroy

  scope :by_status, ->(st) { st.present? && STATUSES.include?(st) ? where(status: st) : all }
  scope :open_tasks, -> { where.not(status: "done") }
  scope :by_topic, ->(tid) { tid.present? ? where(topic_id: tid) : all }
  scope :by_context, ->(ctx) { ctx.present? ? where(context: ctx) : all }
  scope :ordered, -> {
    order(Arel.sql("CASE WHEN due_on IS NULL THEN 1 ELSE 0 END ASC"), due_on: :asc, updated_at: :desc, id: :desc)
  }
  scope :by_position, -> { order(position: :asc, id: :asc) }
  scope :by_status_order, -> {
    order(
      Arel.sql("CASE status WHEN 'next' THEN 1 WHEN 'inbox' THEN 2 WHEN 'waiting' THEN 3 WHEN 'someday' THEN 4 ELSE 5 END ASC"),
      position: :asc,
      id: :asc
    )
  }

  def self.all_contexts
    where.not(context: "").distinct.order(:context).pluck(:context)
  end

  def done?
    status == "done"
  end

  def overdue?
    !done? && due_on.present? && due_on < Date.today
  end

  def status_label
    STATUS_LABELS[status] || status
  end

  # 同一プロジェクト内の未完了タスク間で表示順を 1 つ上/下へ移動する
  def move_in_topic!(direction)
    return false unless topic_id.present?

    siblings = Task.where(topic_id: topic_id).open_tasks.by_position.to_a
    idx = siblings.index { |t| t.id == id }
    return false if idx.nil?

    target_idx = direction.to_s == "up" ? idx - 1 : idx + 1
    return false if target_idx.negative? || target_idx >= siblings.size

    siblings[idx], siblings[target_idx] = siblings[target_idx], siblings[idx]
    ActiveRecord::Base.transaction do
      siblings.each_with_index do |t, i|
        t.update_column(:position, i + 1)
      end
    end
    reload
    true
  end

  private

  def assign_default_position
    return if position.to_i.positive?

    scope = topic_id.present? ? Task.where(topic_id: topic_id) : Task.where(topic_id: nil)
    self.position = (scope.maximum(:position) || 0) + 1
  end

  def sync_completed_at
    if status == "done"
      self.completed_at ||= Time.current
    else
      self.completed_at = nil
    end
  end

  def sync_search_index
    Services::SearchIndex.upsert!(self)
  end

  def remove_from_search_index
    Services::SearchIndex.remove!("Task", id)
  end
end
