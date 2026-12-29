# frozen_string_literal: true

# ==============================================================================
# models/import_batch.rb
# ------------------------------------------------------------------------------
# すべてのデータ取り込み（Phase 1 の CSV/Excel、将来のログや PDF）を共通管理するモデル。
# ファイルの SHA256 ハッシュを保持して二重取り込みを防ぎ、
# バッチ削除時には紐づく子レコードをまるごとロールバック削除します。
# ==============================================================================

class ImportBatch < ActiveRecord::Base
  # dependent: :destroy により、ImportBatch#destroy! を呼ぶと紐づく子レコードも一括削除される
  has_many :metrics, dependent: :destroy
  has_many :documents, dependent: :destroy
  # ログは大量になりやすいため、before_destroy で FTS5 を単一 SQL 削除＋delete_all で高速ロールバック
  has_many :log_entries, dependent: :delete_all
  has_many :topic_items, as: :item, dependent: :destroy
  has_many :topics, through: :topic_items

  before_destroy :cleanup_log_search_entries, prepend: true

  validates :source_type, :file_name, :file_hash, :status, presence: true

  scope :recent, -> { order(imported_at: :desc, id: :desc) }
  scope :succeeded, -> { where(status: "success") }
  scope :failed, -> { where(status: "failed") }

  # 同一 Importer 種別・同一ハッシュで過去に正常取り込み済みかを判定
  # （失敗したバッチは再試行できるよう succeeded スコープに絞っている）
  def self.duplicate?(source_type:, file_hash:)
    succeeded.exists?(source_type: source_type, file_hash: file_hash)
  end

  def success?
    status == "success"
  end

  def failed?
    status == "failed"
  end

  private

  def cleanup_log_search_entries
    Services::SearchIndex.remove_logs_for_batch!(id)
  end
end
