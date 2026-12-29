# frozen_string_literal: true

# ==============================================================================
# importers/base.rb
# ------------------------------------------------------------------------------
# プラグイン式 Importer の基底クラス。
# 新しいデータ形式（ログや PDF 等）を追加したいときは、このクラスを継承して
# `register` と `import_rows(batch)` を実装するだけで取り込み画面に自動追加されます。
# ==============================================================================

require "digest"

module Importers
  # 同一ファイルの二重取り込み時に発生させる専用例外
  class DuplicateImportError < StandardError; end
  # フォーマット不正などの業務エラー用例外
  class ImportError < StandardError; end

  class Base
    # 登録済み Importer クラスを保持するレジストリ（key => Class）
    @registry = {}

    class << self
      attr_reader :registry

      # サブクラス側で `register "metric_csv_xlsx", label: "定期データ (CSV / Excel)"` のように宣言する
      # extensions: 取り込み画面でファイル選択時にこの Importer を自動選択する拡張子（優先拡張子）
      # sort_order: プルダウンでの表示順（小さいほど上。先頭が初期選択になる）
      def register(key, label:, extensions: [], sort_order: 100)
        @source_type = key.to_s
        @label = label
        @extensions = extensions.map { |e| e.to_s.downcase }.freeze
        @sort_order = sort_order
        Base.registry[@source_type] = self
      end

      def source_type
        @source_type || name.split("::").last.downcase
      end

      def label
        @label || source_type
      end

      def extensions
        @extensions || []
      end

      def sort_order
        @sort_order || 100
      end

      # 識別キーから Importer クラスを引く（未登録キーなら ArgumentError）
      def find(key)
        registry.fetch(key.to_s) do
          raise ArgumentError, "Unknown importer: #{key}"
        end
      end

      # 画面のプルダウン選択肢用データを返す（sort_order 順）
      def options
        registry.values.sort_by { |k| [k.sort_order, k.source_type] }.map do |klass|
          { key: klass.source_type, label: klass.label, extensions: klass.extensions }
        end
      end
    end

    attr_reader :file_path, :file_name, :dataset_name, :allow_duplicate
    # 進捗通知用コールバック（message:, done:, total: を受け取る）。非同期取り込みで使用
    attr_accessor :progress_callback

    def initialize(file_path, file_name: nil, dataset_name: nil, allow_duplicate: false)
      @file_path = ensure_utf8(file_path)
      @file_name = ensure_utf8(file_name.presence || File.basename(@file_path))
      @dataset_name = ensure_utf8(dataset_name).strip.presence
      @allow_duplicate = allow_duplicate
      @progress_callback = nil
    end

    # 取り込みを実行する（失敗時は例外を送出する Ruby 慣習の `!` メソッド）
    def run!
      perform!(prepare_batch!)
    end

    # 二重取り込みチェックを行い、pending 状態の履歴レコードを作成して返す
    # （非同期取り込みでは、ここまでをリクエスト中に同期実行して重複エラーを即時に返す）
    def prepare_batch!
      raise ImportError, "ファイルが見つかりません: #{file_path}" unless File.exist?(file_path)

      # 1. ファイル内容の SHA256 ハッシュを算出し、二重取り込みを防止
      file_hash = Digest::SHA256.file(file_path).hexdigest
      if !allow_duplicate && ImportBatch.duplicate?(source_type: self.class.source_type, file_hash: file_hash)
        raise DuplicateImportError, "同一ファイルはすでに取り込まれています（取り込み中を含む / SHA256: #{file_hash[0, 12]}...）"
      end

      # 2. 先に pending 状態の履歴レコードを作成（失敗時にも履歴とエラー内容を残すため）
      ImportBatch.create!(
        source_type: self.class.source_type,
        file_name: file_name,
        file_hash: file_hash,
        status: "pending",
        imported_at: Time.current
      )
    end

    # prepare_batch! で作成したバッチに対して取り込み本体を実行する
    def perform!(batch)
      # 3. トランザクション内でサブクラスの取り込み処理を実行。途中失敗時は全行ロールバック
      count = 0
      report_progress("取り込みを開始しています")
      ActiveRecord::Base.transaction do
        count = import_rows(batch)
        batch.update!(record_count: count, status: "success")
      end
      batch
    rescue StandardError => e
      # トランザクション外で失敗ステータスとエラー詳細を記録してから例外を再送出
      batch.update!(status: "failed", error_message: "#{e.class}: #{e.message}")
      raise
    end

    # 例外を握りつぶして最新の ImportBatch を返す非破壊版（IRB 等での簡易実行向け）
    def run
      run!
    rescue DuplicateImportError
      raise
    rescue StandardError
      ImportBatch.recent.first
    end

    protected

    # サブクラスで必ず実装する取り込み本体（登録した件数を Integer で返す）
    def import_rows(_batch)
      raise NotImplementedError, "#{self.class}#import_rows must be implemented"
    end

    # 進捗を通知する（コールバック未設定の同期取り込みでは何もしない）
    # ※ トランザクション内の DB 更新は他接続から見えないため、進捗はプロセス内メモリで共有する
    def report_progress(message, done: nil, total: nil)
      progress_callback&.call(message: message, done: done, total: total)
    rescue StandardError
      nil
    end

    # UTF-8（BOM あり/なし）と Shift_JIS (CP932) を自動判定して UTF-8 文字列へ変換する
    def read_utf8_text(path)
      raw = File.binread(path)
      # Ruby 2.6+ の「終端なし範囲 (3..)」で先頭 3 バイトの UTF-8 BOM を除去
      raw = raw.byteslice(3..) if raw.start_with?("\xEF\xBB\xBF".b)

      ensure_utf8(raw)
    end

    # ASCII-8BIT（BINARY）タグ付き文字列や不正バイト列を安全に UTF-8 へ正規化する
    # （Rack の multipart ファイル名や PDF 抽出テキストの Encoding::UndefinedConversionError 対策）
    def ensure_utf8(value)
      s = value.to_s
      return s if s.encoding == Encoding::UTF_8 && s.valid_encoding?
      return s.scrub if s.encoding == Encoding::UTF_8

      if s.encoding == Encoding::ASCII_8BIT
        utf8 = s.dup.force_encoding(Encoding::UTF_8)
        return utf8 if utf8.valid_encoding?

        return s.encode(Encoding::UTF_8, Encoding::Windows_31J, invalid: :replace, undef: :replace)
      end

      s.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
    end
  end
end
