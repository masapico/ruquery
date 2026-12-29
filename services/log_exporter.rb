# frozen_string_literal: true

# ==============================================================================
# services/log_exporter.rb
# ------------------------------------------------------------------------------
# 絞り込み済み LogEntry リレーションを CSV（UTF-8 BOM 付き）または
# Miru 連携用フラット JSON 配列へ変換するエクスポートサービス。
# ==============================================================================

require "csv"
require "json"

module Services
  class LogExporter
    UTF8_BOM = "\uFEFF"

    def initialize(relation)
      @relation = relation
    end

    def to_csv
      csv_body = CSV.generate do |csv|
        csv << %w[発生日時 レベル コンポーネント メッセージ コンテキスト(JSON)]
        @relation.find_each do |entry|
          csv << [
            entry.occurred_at&.strftime("%Y-%m-%d %H:%M:%S"),
            entry.level,
            entry.component,
            entry.message,
            entry.context.present? ? JSON.generate(entry.context) : ""
          ]
        end
      end

      UTF8_BOM + csv_body
    end

    # `/miru/` へそのまま流し込めるフラット JSON 配列
    def to_miru_json(limit: 5000)
      rows = @relation.limit(limit).map do |entry|
        base = {
          "occurred_at" => entry.occurred_at&.strftime("%Y-%m-%d %H:%M:%S"),
          "date" => entry.occurred_at&.strftime("%Y-%m-%d"),
          "hour" => entry.occurred_at&.strftime("%Y-%m-%d %H:00"),
          "level" => entry.level,
          "component" => entry.component.presence || "(none)",
          "message" => entry.first_line.slice(0, 200),
          "count" => 1
        }

        if entry.context.is_a?(Hash)
          entry.context.each do |k, v|
            key = k.to_s
            next if base.key?(key) || v.is_a?(Hash) || v.is_a?(Array)

            base[key] = v
          end
        end

        base
      end

      JSON.generate(rows)
    end
  end
end
