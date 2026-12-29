# frozen_string_literal: true

# ==============================================================================
# models/document.rb
# ------------------------------------------------------------------------------
# Phase 2 の非構造化資料・メモモデル（テーブル: documents）。
# PDF / Excel / テキスト / Markdown から抽出した本文、および画面で直接入力した
# メモ（doc_type: "note"）を一元管理し、SQLite FTS5 横断検索へ自動同期します。
# ==============================================================================

class Document < ActiveRecord::Base
  DOC_TYPES = %w[pdf xlsx txt md csv note].freeze

  belongs_to :import_batch, optional: true

  validates :title, presence: true
  validates :doc_type, inclusion: { in: DOC_TYPES }

  after_commit :sync_search_index, on: %i[create update]
  after_commit :remove_from_search_index, on: :destroy

  scope :recent, -> { order(Arel.sql("COALESCE(reference_date, DATE(created_at)) DESC"), id: :desc) }
  scope :by_type, ->(t) { t.present? ? where(doc_type: t) : all }
  scope :by_tag, ->(tag) {
    return all if tag.blank?

    pattern = "%#{sanitize_sql_like(tag.to_s.strip)}%"
    where("tags LIKE ?", pattern)
  }
  scope :in_period, ->(from = nil, to = nil) {
    rel = all
    rel = rel.where("reference_date >= ?", Metric.parse_date(from)) if from.present?
    rel = rel.where("reference_date <= ?", Metric.parse_date(to)) if to.present?
    rel
  }
  scope :search, ->(query) {
    return all if query.blank?

    pattern = "%#{sanitize_sql_like(query.to_s.strip)}%"
    where("title LIKE :q OR body_text LIKE :q OR tags LIKE :q OR file_path LIKE :q", q: pattern)
  }

  def self.all_tags
    where.not(tags: "").pluck(:tags)
         .flat_map { |t| t.split(/[,、\s]+/) }
         .map(&:strip)
         .reject(&:empty?)
         .uniq
         .sort
  end

  def tag_list
    tags.to_s.split(/[,、]+/).map(&:strip).reject(&:empty?)
  end

  def note?
    doc_type == "note"
  end

  private

  def sync_search_index
    Services::SearchIndex.upsert!(self)
  end

  def remove_from_search_index
    Services::SearchIndex.remove!("Document", id)
  end
end
