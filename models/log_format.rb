# frozen_string_literal: true

# ==============================================================================
# models/log_format.rb
# ------------------------------------------------------------------------------
# 職場固有のログ形式（カスタム正規表現や CSV/TSV 列マッピング）を
# 名前付きプロファイルとして保存・再利用するためのモデル。
# ==============================================================================

class LogFormat < ActiveRecord::Base
  PARSER_TYPES = %w[regex field_regex csv_tsv].freeze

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
    if parser_type == "regex"
      if pattern.to_s.strip.empty?
        errors.add(:pattern, "正規表現パターンを入力してください")
        return
      end

      Regexp.new(pattern)
    elsif parser_type == "field_regex"
      fields = %w[time_regex level_regex component_regex message_regex]
      values = fields.map { |k| [k, opts[k].to_s.strip] }.reject { |_, v| v.empty? }
      if values.empty?
        errors.add(:options, "項目別正規表現を 1 つ以上入力してください")
        return
      end

      values.each do |k, v|
        Regexp.new(v)
      rescue RegexpError => e
        errors.add(:options, "#{k} の正規表現構文エラー: #{e.message}")
      end
    end
  rescue RegexpError => e
    errors.add(:pattern, "正規表現の構文エラー: #{e.message}")
  end
end
