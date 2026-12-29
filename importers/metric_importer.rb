# frozen_string_literal: true

# ==============================================================================
# importers/metric_importer.rb
# ------------------------------------------------------------------------------
# CSV（UTF-8 / Shift_JIS）および Excel（.xlsx）を読み込んで Metric へ一括登録する Importer。
# 日本語ヘッダ（日付・部署・金額 等）と英語ヘッダの両方を柔軟に吸収し、
# 定義外の列はすべて metadata (JSON) として自動保存します。
# ==============================================================================

require "csv"
require "date"
require "json"
require "roo"

module Importers
  class MetricImporter < Base
    register "metric_csv_xlsx", label: "定期データ (CSV / Excel)", extensions: %w[.csv .xlsx], sort_order: 10

    # モデルの各カラムに対応するヘッダ名の別名リスト（先頭一致順に採用）
    HEADER_ALIASES = {
      recorded_on: %w[recorded_on date 日付 集計日 計上日 発生日 対象日],
      dataset_name: %w[dataset_name dataset データ種別 種別],
      category: %w[category 部署 カテゴリ 分類 部門],
      sub_category: %w[sub_category 細分類 サブカテゴリ 小分類 担当],
      title: %w[title 項目名 案件名 名称 内容 摘要],
      amount: %w[amount 金額 数値 件数 工数 値 実績]
    }.freeze

    # SQLite へ一括挿入（insert_all!）する際の 1 チャンクあたり件数
    CHUNK_SIZE = 500

    protected

    def import_rows(batch)
      report_progress("ファイルを読み込んでいます")
      rows = extract_rows
      raise ImportError, "取り込み対象のデータ行が見つかりませんでした" if rows.empty?

      now = Time.current
      default_dataset = dataset_name || File.basename(file_name, ".*")
      records = []
      total_rows = rows.size

      rows.each_with_index do |raw_row, idx|
        report_progress("行を検証しています", done: idx, total: total_rows) if (idx % 1000).zero?
        line_no = idx + 2 # 1 行目はヘッダなのでデータ行は 2 行目から
        normalized = normalize_row(raw_row, line_no: line_no, default_dataset: default_dataset)
        next if normalized.nil?

        records << normalized.merge(
          import_batch_id: batch.id,
          created_at: now,
          updated_at: now
        )
      end

      raise ImportError, "有効なデータ行が 0 件でした" if records.empty?

      # ActiveRecord 6+ のバルクインサート `insert_all!` で高速に登録
      # （1 件ずつ create! するより数千行の取り込みが圧倒的に速い）
      records.each_slice(CHUNK_SIZE).with_index do |chunk, i|
        report_progress("データベースへ登録しています", done: i * CHUNK_SIZE, total: records.size)
        Metric.insert_all!(chunk)
      end

      # insert_all! はコールバックをスキップするため、FTS5 検索インデックスへまとめて同期
      report_progress("検索インデックスを更新しています", done: records.size, total: records.size)
      Services::SearchIndex.index_metrics_for_batch!(batch)

      records.size
    end

    private

    # 拡張子に応じて CSV / Excel パーサーを振り分ける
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

    # Roo を使って Excel (.xlsx) の先頭シートを配列ハッシュへ変換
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

    # 1 行分の生ハッシュを Metric カラム + metadata ハッシュへ正規化する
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
      # マッピングされなかった余剰列はすべて metadata に残す
      extra = cleaned.reject { |k, _| used_keys.include?(k) }

      {
        dataset_name: mapped[:dataset_name].to_s.strip.presence || default_dataset,
        recorded_on: recorded_on,
        category: mapped[:category].to_s.strip,
        sub_category: mapped[:sub_category].to_s.strip,
        title: mapped[:title].to_s.strip,
        amount: amount,
        # Metric モデル側で `serialize :metadata, coder: JSON` を宣言しているため Hash のまま渡す
        metadata: extra.empty? ? nil : extra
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

    # カンマや通貨記号（¥・円）を取り除いて誤差の出ない BigDecimal へ変換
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
