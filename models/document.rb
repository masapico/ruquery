# frozen_string_literal: true

# ==============================================================================
# models/document.rb
# ------------------------------------------------------------------------------
# Phase 2 の非構造化資料・メモモデル（テーブル: documents）。
# PDF / Excel / テキスト / Markdown から抽出した本文、および画面で直接入力した
# メモ（doc_type: "note"）を一元管理し、SQLite FTS5 横断検索へ自動同期します。
# ==============================================================================

class Document < ActiveRecord::Base
  DOC_TYPES = %w[pdf xlsx txt md csv tsv json note].freeze
  MIRU_LOADABLE_TYPES = %w[csv xlsx tsv json].freeze
  UPLOADS_DIR = File.expand_path(File.join(RuQuery::ROOT, "db", "uploads"))

  belongs_to :import_batch, optional: true
  has_many :evidence_links, dependent: :destroy
  has_many :miru_snapshots, through: :evidence_links
  has_many :topic_items, as: :item, dependent: :destroy
  has_many :topics, through: :topic_items
  has_many :tasks, dependent: :nullify

  validates :title, presence: true
  validates :doc_type, inclusion: { in: DOC_TYPES }

  after_commit :sync_search_index, on: %i[create update]
  after_commit :remove_from_search_index, on: :destroy
  after_commit :delete_stored_file, on: :destroy
  after_commit :cleanup_empty_import_batch, on: :destroy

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

  def stored_file_full_path
    return nil if stored_file_path.blank?

    candidate = File.expand_path(File.join(UPLOADS_DIR, File.basename(stored_file_path)))
    return nil unless candidate.start_with?("#{UPLOADS_DIR}#{File::SEPARATOR}") || candidate.start_with?("#{UPLOADS_DIR}/")

    File.file?(candidate) ? candidate : nil
  end

  def stored_file?
    !stored_file_full_path.nil?
  end

  def pdf_previewable?
    doc_type == "pdf" && stored_file?
  end

  def miru_loadable?
    MIRU_LOADABLE_TYPES.include?(doc_type) && stored_file?
  end

  def miru_filename
    base = File.basename(file_path.to_s.strip)
    base = title.to_s.strip if base.empty?
    base = "document_#{id}" if base.empty?
    ext = ".#{doc_type}"
    base.downcase.end_with?(ext) ? base : "#{base}#{ext}"
  end

  # 本文をページ（--- Page N ---）または Excel シート（[Sheet: ...]）単位に分割し、
  # compact: true のときは PDF 特有の過剰な空行・行頭余白を読みやすく整形する
  def parsed_pages(compact: true)
    raw = body_text.to_s
    return [] if raw.strip.empty?

    if raw.match?(/^--- Page \d+ ---\r?\n/)
      parts = raw.split(/^--- Page (\d+) ---\r?\n/)
      pages = []
      i = 1
      while i < parts.length
        num = parts[i].to_i
        content = parts[i + 1].to_s
        pages << { number: num, label: "Page #{num}", text: format_page_text(content, compact: compact) }
        i += 2
      end
      pages
    elsif raw.match?(/^\[Sheet: .+?\]\r?\n/)
      parts = raw.split(/^\[Sheet: (.+?)\]\r?\n/)
      pages = []
      i = 1
      while i < parts.length
        sheet_name = parts[i].to_s
        content = parts[i + 1].to_s
        pages << { number: nil, label: "Sheet: #{sheet_name}", text: format_page_text(content, compact: false) }
        i += 2
      end
      pages
    else
      [{ number: nil, label: "本文", text: format_page_text(raw, compact: compact && doc_type == "pdf") }]
    end
  end

  # 検索インデックス（FTS5）向けのテキストを返す。
  # PDF はリフロー整形後のテキストを使うことで、改行をまたいだ語句も検索にヒットする。
  def searchable_body_text
    return body_text.to_s unless doc_type == "pdf"

    parsed_pages(compact: true).map { |pg| pg[:text] }.join("\n\n")
  end

  private

  def format_page_text(text, compact:)
    normalized = text.to_s.gsub("\r\n", "\n")
    return normalized.strip unless compact

    Services::PdfTextReflower.reflow(normalized)
  end

  def sync_search_index
    Services::SearchIndex.upsert!(self)
  end

  def remove_from_search_index
    Services::SearchIndex.remove!("Document", id)
  end

  def delete_stored_file
    path = stored_file_full_path
    FileUtils.rm_f(path) if path
  end

  # 資料削除後に子レコードが空になった ImportBatch を片付け、同一ファイルの再取り込みを可能にする
  def cleanup_empty_import_batch
    return if import_batch_id.blank?

    batch = ImportBatch.find_by(id: import_batch_id)
    return unless batch
    return if batch.documents.exists? || batch.metrics.exists?

    batch.destroy
  end
end
