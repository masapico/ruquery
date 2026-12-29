# frozen_string_literal: true

require "digest"

module Importers
  class DuplicateImportError < StandardError; end
  class ImportError < StandardError; end

  class Base
    @registry = {}

    class << self
      attr_reader :registry

      def register(key, label:)
        @source_type = key.to_s
        @label = label
        Base.registry[@source_type] = self
      end

      def source_type
        @source_type || name.split("::").last.downcase
      end

      def label
        @label || source_type
      end

      def find(key)
        registry.fetch(key.to_s) do
          raise ArgumentError, "Unknown importer: #{key}"
        end
      end

      def options
        registry.values.map { |klass| { key: klass.source_type, label: klass.label } }
      end
    end

    attr_reader :file_path, :file_name, :dataset_name, :allow_duplicate

    def initialize(file_path, file_name: nil, dataset_name: nil, allow_duplicate: false)
      @file_path = file_path.to_s
      @file_name = (file_name.presence || File.basename(@file_path)).to_s
      @dataset_name = dataset_name.to_s.strip.presence
      @allow_duplicate = allow_duplicate
    end

    def run!
      raise ImportError, "ファイルが見つかりません: #{file_path}" unless File.exist?(file_path)

      file_hash = Digest::SHA256.file(file_path).hexdigest
      if !allow_duplicate && ImportBatch.duplicate?(source_type: self.class.source_type, file_hash: file_hash)
        raise DuplicateImportError, "同一ファイルはすでに正常に取り込まれています（SHA256: #{file_hash[0, 12]}...）"
      end

      batch = ImportBatch.create!(
        source_type: self.class.source_type,
        file_name: file_name,
        file_hash: file_hash,
        status: "pending",
        imported_at: Time.current
      )

      begin
        count = 0
        ActiveRecord::Base.transaction do
          count = import_rows(batch)
          batch.update!(record_count: count, status: "success")
        end
        batch
      rescue StandardError => e
        batch.update!(status: "failed", error_message: "#{e.class}: #{e.message}")
        raise
      end
    end

    def run
      run!
    rescue DuplicateImportError
      raise
    rescue StandardError
      ImportBatch.recent.first
    end

    protected

    def import_rows(_batch)
      raise NotImplementedError, "#{self.class}#import_rows must be implemented"
    end

    # UTF-8 (with/without BOM) and Shift_JIS / CP932 auto-detection
    def read_utf8_text(path)
      raw = File.binread(path)
      raw = raw.byteslice(3..) if raw.start_with?("\xEF\xBB\xBF".b)

      utf8 = raw.dup.force_encoding(Encoding::UTF_8)
      return utf8 if utf8.valid_encoding?

      raw.encode(Encoding::UTF_8, Encoding::Windows_31J, invalid: :replace, undef: :replace)
    end
  end
end
