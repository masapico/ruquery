# frozen_string_literal: true

class ImportBatch < ActiveRecord::Base
  has_many :metrics, dependent: :destroy

  validates :source_type, :file_name, :file_hash, :status, presence: true

  scope :recent, -> { order(imported_at: :desc, id: :desc) }
  scope :succeeded, -> { where(status: "success") }
  scope :failed, -> { where(status: "failed") }

  def self.duplicate?(source_type:, file_hash:)
    succeeded.exists?(source_type: source_type, file_hash: file_hash)
  end

  def success?
    status == "success"
  end

  def failed?
    status == "failed"
  end
end
