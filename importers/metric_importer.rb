# frozen_string_literal: true

require "csv"
require "date"
require "json"
require "roo"

module Importers
  class MetricImporter < Base
    register "metric_csv_xlsx", label: "定期データ (CSV / Excel)"

    HEADER_ALIASES = {
      recorded_on: %w[recorded_on date 日付 集計日 計上日 発生日 対象日],
      dataset_name: %w[dataset_name dataset データ種別 種別],
      category: %w[category 部署 カテゴリ 分類 部門],
      sub_category: %w[sub_category 細分類 サブカテゴリ 小分類 担当],
      title: %w[title 項目名 案件名 名称 内容 摘要],
      amount: %w[amount 金額 数値 件数 工数 値 実績]
    }.freeze

    CHUNK_SIZE = 500

    protected

    def import_rows(batch)
      rows = extract_rows
      raise ImportError, "取り込み対象のデータ行が見つかりませんでした" if rows.empty?

      now = Time.current
      default_dataset = dataset_name || File.basename(file_name, ".*")
      records = []

      rows.each_with_index do |raw_row, idx|
        line_no = idx + 2
        normalized = normalize_row(raw_row, line_no: line_no, default_dataset: default_dataset)
        next if normalized.nil?

        records << normalized.merge(
          import_batch_id: batch.id,
          created_at: now,
          updated_at: now
        )
      end

      raise ImportError, "有効なデータ行が 0 件でした" if records.empty?

      records.each_slice(CHUNK_SIZE) do |chunk|
        Metric.insert_all!(chunk)
      end

      records.size
    end

    private

    def extract_rows
      ext = File.extname(file_name).downcase
      case ext
      when ".csv"
        parse_csv
      when ".xlsx"
        parse_xlsx
      else
        raise ImportError, "未対応のファイル形式です: #{ext}（.csv または .xlsx を指定してください）"
      end
    end

    def parse_csv
      text = read_utf8_text(file_path)
      table = CSV.parse(text, headers: true, skip_blanks: true)
      table.map(&:to_h)
    end

    def parse_xlsx
      spreadsheet = Roo::Excelx.new(file_path)
      sheet = spreadsheet.sheet(0)
      return [] if sheet.last_row.nil? || sheet.last_row < 2

      headers = sheet.row(1).map { |h| h.to_s.strip }
      rows = []
      (2..sheet.last_row).each do |row_idx|
        values = sheet.row(row_idx)
        next if values.all? { |v| v.nil? || v.to_s.strip.empty? }

        rows << headers.zip(values).to_h
      end
      rows
    end

    def normalize_row(raw_row, line_no:, default_dataset:)
      cleaned = {}
      raw_row.each do |k, v|
        next if k.nil?

        key = k.to_s.strip
        next if key.empty?

        cleaned[key] = v
      end
      return nil if cleaned.values.all? { |v| v.nil? || v.to_s.strip.empty? }

      mapped = {}
      used_keys = []

      HEADER_ALIASES.each do |field, aliases|
        matched_key = cleaned.keys.find { |k| aliases.include?(k.downcase) || aliases.include?(k) }
        next unless matched_key

        mapped[field] = cleaned[matched_key]
        used_keys << matched_key
      end

      recorded_on = parse_date_value(mapped[:recorded_on], line_no)
      amount = parse_amount_value(mapped[:amount], line_no)
      extra = cleaned.reject { |k, _| used_keys.include?(k) }

      {
        dataset_name: mapped[:dataset_name].to_s.strip.presence || default_dataset,
        recorded_on: recorded_on,
        category: mapped[:category].to_s.strip,
        sub_category: mapped[:sub_category].to_s.strip,
        title: mapped[:title].to_s.strip,
        amount: amount,
        metadata: extra.empty? ? nil : extra.to_json
      }
    end

    def parse_date_value(val, line_no)
      return val if val.is_a?(Date)
      return val.to_date if val.respond_to?(:to_date) && !val.is_a?(String)

      str = val.to_s.strip
      raise ImportError, "#{line_no}行目: 日付（recorded_on / 日付）が空です" if str.empty?

      Date.parse(str.tr("/", "-"))
    rescue Date::Error
      raise ImportError, "#{line_no}行目: 日付を解釈できません: #{str}"
    end

    def parse_amount_value(val, line_no)
      return BigDecimal(val.to_s) if val.is_a?(Numeric)

      str = val.to_s.strip.delete(",").delete("¥").delete("円")
      raise ImportError, "#{line_no}行目: 数値（amount / 金額・件数）が空です" if str.empty?

      BigDecimal(str)
    rescue ArgumentError
      raise ImportError, "#{line_no}行目: 数値を解釈できません: #{val}"
    end
  end
end
