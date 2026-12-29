# frozen_string_literal: true

# ==============================================================================
# models/topic.rb
# ------------------------------------------------------------------------------
# プロジェクト／案件モデル（テーブル: topics、GTD の Project に相当）。
# 1 つの案件に対してタスク・Miru スナップショット・資料・取り込みバッチを束ねます。
# ==============================================================================

class Topic < ActiveRecord::Base
  STATUSES = %w[active archived].freeze

  has_many :topic_items, dependent: :destroy
  # プロジェクトを削除してもタスクは消さず未所属として残す
  has_many :tasks, dependent: :nullify

  validates :title, presence: true
  validates :status, inclusion: { in: STATUSES }

  after_commit :sync_search_index, on: %i[create update]
  after_commit :remove_from_search_index, on: :destroy

  scope :active, -> { where(status: "active") }
  scope :archived, -> { where(status: "archived") }
  scope :recent, -> { order(updated_at: :desc, id: :desc) }

  def active?
    status == "active"
  end

  def archived?
    status == "archived"
  end

  def snapshots
    ids = topic_items.where(item_type: "MiruSnapshot").order(:position, :id).pluck(:item_id)
    return MiruSnapshot.none if ids.empty?

    MiruSnapshot.where(id: ids).recent
  end

  def documents
    ids = topic_items.where(item_type: "Document").order(:position, :id).pluck(:item_id)
    return Document.none if ids.empty?

    Document.where(id: ids).recent
  end

  def import_batches
    ids = topic_items.where(item_type: "ImportBatch").order(:position, :id).pluck(:item_id)
    return ImportBatch.none if ids.empty?

    ImportBatch.where(id: ids).recent
  end

  def attach!(record)
    topic_items.find_or_create_by!(item_type: record.class.name, item_id: record.id)
  end

  private

  def sync_search_index
    Services::SearchIndex.upsert!(self)
  end

  def remove_from_search_index
    Services::SearchIndex.remove!("Topic", id)
  end
end
