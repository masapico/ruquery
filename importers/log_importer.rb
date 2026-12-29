# frozen_string_literal: true

# ==============================================================================
# importers/log_importer.rb
# ------------------------------------------------------------------------------
# ログファイル（.log / .txt / .jsonl / .csv / .tsv 等）を Services::LogParser で
# パースし、LogEntry へ一括登録（insert_all!）＆ FTS5 同期する Importer。
# ==============================================================================

module Importers
  class LogImporter < Base
    register "app_log", label: "ログデータ (.log / .txt / .jsonl / .csv)",
                        extensions: %w[.log .jsonl .ndjson .json .tsv], sort_order: 30

    CHUNK_SIZE = 500

    attr_reader :parser_config

    def initialize(file_path, file_name: nil, dataset_name: nil, allow_duplicate: false, parser_config: {})
      super(file_path, file_name: file_name, dataset_name: dataset_name, allow_duplicate: allow_duplicate)
      @parser_config = parser_config.is_a?(Hash) ? parser_config.transform_keys(&:to_sym) : {}
    end

    protected

    def import_rows(batch)
      report_progress("ログファイルを読み込んでいます")
      text = read_utf8_text(file_path)
      raise ImportError, "ログファイルが空です" if text.strip.empty?

      parser = Services::LogParser.new(
        parser_type: parser_config[:parser_type].presence || "auto",
        pattern: parser_config[:pattern].to_s,
        options: parser_config[:options] || {},
        default_component: dataset_name.to_s,
        fallback_time: File.mtime(file_path)
      )

      report_progress("ログを解析しています")
      result = parser.parse_text(text)
      raise ImportError, result[:error] if result[:error].present?

      entries = result[:entries]
      raise ImportError, "取り込み対象のログ行が見つかりませんでした" if entries.empty?

      now = Time.current
      records = entries.map do |e|
        {
          import_batch_id: batch.id,
          occurred_at: e[:occurred_at] || now,
          level: e[:level] || "UNKNOWN",
          component: e[:component].to_s,
          message: e[:message].to_s,
          context: e[:context],
          created_at: now,
          updated_at: now
        }
      end

      records.each_slice(CHUNK_SIZE).with_index do |chunk, i|
        report_progress("データベースへ登録しています", done: i * CHUNK_SIZE, total: records.size)
        LogEntry.insert_all!(chunk)
      end

      # insert_all! はコールバックをスキップするため、バッチ単位で FTS5 インデックスへ一括同期
      report_progress("検索インデックスを更新しています", done: records.size, total: records.size)
      Services::SearchIndex.index_logs_for_batch!(batch)

      records.size
    end
  end
end
