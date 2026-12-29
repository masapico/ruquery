# frozen_string_literal: true

# ==============================================================================
# models/evidence_link.rb
# ------------------------------------------------------------------------------
# Miru スナップショット（グラフ・吹き出しコメント）と非構造化資料（Document）を
# 紐づけ、「数字のなぜ？」の根拠を辿れるようにするモデル。
# ==============================================================================

class EvidenceLink < ActiveRecord::Base
  belongs_to :miru_snapshot
  belongs_to :document

  validates :miru_snapshot_id, :document_id, presence: true

  scope :recent, -> { order(created_at: :desc, id: :desc) }
end
