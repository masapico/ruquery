# frozen_string_literal: true

# ==============================================================================
# models/topic_item.rb
# ------------------------------------------------------------------------------
# Topic（プロジェクト）と MiruSnapshot / Document / ImportBatch を結ぶ
# ポリモーフィック中間モデル。
# ==============================================================================

class TopicItem < ActiveRecord::Base
  ALLOWED_TYPES = %w[MiruSnapshot Document ImportBatch].freeze

  belongs_to :topic
  belongs_to :item, polymorphic: true

  validates :item_type, inclusion: { in: ALLOWED_TYPES }
  validates :item_id, uniqueness: { scope: %i[topic_id item_type] }
end
