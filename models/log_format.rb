# frozen_string_literal: true

# ==============================================================================
# models/log_format.rb
# ------------------------------------------------------------------------------
# 職場固有のログ形式（カスタム正規表現や CSV/TSV 列マッピング）を
# 名前付きプロファイルとして保存・再利用するためのモデル。
# ==============================================================================

class LogFormat < ActiveRecord::Base
  PARSER_TYPES = %w[regex csv_tsv].freeze

  serialize :options, coder: JSON

  validates :name, presence: true, uniqueness: true
  validates :parser_type, inclusion: { in: PARSER_TYPES }
  validate :validate_regex_pattern

  scope :ordered, -> { order(:name) }

  def opts
    options.is_a?(Hash) ? options : {}
  end

  def to_parser_config
    {
      parser_type: parser_type,
      pattern: pattern.to_s,
      options: opts
    }
  end

  def to_h_for_ui
    {
      id: id,
      name: name,
      parser_type: parser_type,
      pattern: pattern.to_s,
      options: opts
    }
  end

  private

  def validate_regex_pattern
    return unless parser_type == "regex"

    if pattern.to_s.strip.empty?
      errors.add(:pattern, "正規表現パターンを入力してください")
      return
    end

    Regexp.new(pattern)
  rescue RegexpError => e
    errors.add(:pattern, "正規表現の構文エラー: #{e.message}")
  end
end
