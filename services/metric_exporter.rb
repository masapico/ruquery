# frozen_string_literal: true

# ==============================================================================
# services/metric_exporter.rb
# ------------------------------------------------------------------------------
# ActiveRecord の絞り込み結果（Metric::ActiveRecord_Relation）を受け取り、
# CSV（UTF-8 BOM 付き）または Excel (.xlsx / caxlsx) バイナリへ変換するサービス。
# ==============================================================================

require "csv"
require "json"
require "caxlsx"

module Services
  class MetricExporter
    HEADERS = %w[日付 データ種別 カテゴリ 細分類 項目名 金額・数値 追加項目(JSON)].freeze

    def initialize(relation)
      @relation = relation
    end

    # Windows 版 Excel でダブルクリックしても日本語が文字化けしないよう、先頭に UTF-8 BOM を付与
    def to_csv
      csv_body = CSV.generate do |csv|
        csv << HEADERS
        # find_each は 1,000 件ずつバッチ取得するため、大量レコードでもメモリ消費を抑えられる
        @relation.find_each do |m|
          csv << row_values(m)
        end
      end
      "\uFEFF#{csv_body}"
    end

    # caxlsx を使ってスタイル付きの Excel (.xlsx) ファイルをオンメモリ生成
    def to_xlsx
      package = Axlsx::Package.new
      package.workbook.add_worksheet(name: "Metrics") do |sheet|
        header_style = sheet.styles.add_style(
          b: true,
          bg_color: "9E1B24",
          fg_color: "FFFFFF",
          alignment: { horizontal: :center }
        )
        number_style = sheet.styles.add_style(format_code: "#,##0.##")

        sheet.add_row(HEADERS, style: header_style)
        @relation.find_each do |m|
          sheet.add_row(
            row_values(m),
            style: [nil, nil, nil, nil, nil, number_style, nil]
          )
        end
      end

      package.to_stream.read
    end

    # Miru 連携用のフラットな JSON 配列を生成（metadata のキーも列として展開）
    def to_miru_rows
      records = @relation.to_a
      extra_keys = []
      records.each do |m|
        next unless m.metadata.is_a?(Hash)

        m.metadata.each_key do |k|
          key = k.to_s
          extra_keys << key unless extra_keys.include?(key)
        end
      end

      records.map do |m|
        row = {
          "日付" => m.recorded_on&.iso8601,
          "データ種別" => m.dataset_name,
          "カテゴリ" => m.category,
          "細分類" => m.sub_category,
          "項目名" => m.title,
          "金額・数値" => m.amount.to_f
        }
        extra_keys.each do |k|
          val = m.metadata.is_a?(Hash) ? (m.metadata[k] || m.metadata[k.to_sym]) : nil
          row[k] = val
        end
        row
      end
    end

    def to_miru_json
      JSON.generate(to_miru_rows)
    end

    private

    def row_values(metric)
      [
        metric.recorded_on&.iso8601,
        metric.dataset_name,
        metric.category,
        metric.sub_category,
        metric.title,
        metric.amount.to_f,
        metric.metadata.present? ? metric.metadata.to_json : ""
      ]
    end
  end
end
