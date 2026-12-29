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
  scope :in_progress, -> { where(status: "pending") }

  # 同一 Importer 種別・同一ハッシュで過去に正常取り込み済み（または取り込み中）かを判定
  # （失敗したバッチは再試行できるよう対象外）
  def self.duplicate?(source_type:, file_hash:)
    where(status: %w[success pending]).exists?(source_type: source_type, file_hash: file_hash)
  end

  # サーバー異常終了等で pending のまま残ったバッチを失敗扱いにする（起動時に呼ぶ）
  def self.fail_interrupted!
    in_progress.update_all(
      status: "failed",
      error_message: "サーバー停止により取り込みが中断されました。もう一度取り込んでください。",
      updated_at: Time.current
    )
  end

  def success?
    status == "success"
  end

  def failed?
    status == "failed"
  end

  def pending?
    status == "pending"
  end

  def result_url(preloaded_doc: :unset)
    return nil unless success?

    case source_type
    when "app_log"
      "/logs?batch_id=#{id}"
    when "document_file"
      doc = preloaded_doc == :unset ? documents.first : preloaded_doc
      doc ? "/documents/#{doc.id}" : "/documents"
    else
      "/records?batch_id=#{id}"
    end
  end

  def miru_url(preloaded_doc: :unset)
    return nil unless success?

    case source_type
    when "app_log"
      "/miru/?source=logs&batch_id=#{id}"
    when "document_file"
      doc = preloaded_doc == :unset ? documents.first : preloaded_doc
      doc&.miru_loadable? ? "/miru/?source=document&document_id=#{doc.id}" : nil
    when "metric_csv_xlsx"
      "/miru/?batch_id=#{id}"
    end
  end

  private

  def cleanup_log_search_entries
    Services::SearchIndex.remove_logs_for_batch!(id)
  end
end
