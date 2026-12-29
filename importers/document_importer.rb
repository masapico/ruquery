# frozen_string_literal: true

# ==============================================================================
# importers/document_importer.rb
# ------------------------------------------------------------------------------
# PDF (.pdf) / Excel (.xlsx) / テキスト (.txt, .md, .csv) から本文テキストを抽出し、
# Document テーブルへ登録する Importer。
# `Importers::Base` を継承しているため、/imports 画面にも自動で選択肢に追加されます。
# ==============================================================================

require "date"
require "pdf-reader"
require "roo"

module Importers
  class DocumentImporter < Base
    register "document_file", label: "資料・表ファイル (PDF / Excel / CSV / TSV / JSON / テキスト)",
                              extensions: %w[.pdf .txt .md .markdown], sort_order: 20

    SUPPORTED_EXTS = {
      ".pdf" => "pdf",
      ".xlsx" => "xlsx",
      ".txt" => "txt",
      ".md" => "md",
      ".markdown" => "md",
      ".csv" => "csv",
      ".tsv" => "tsv",
      ".json" => "json"
    }.freeze

    attr_reader :doc_title, :reference_date, :tags, :original_path, :created_document

    def initialize(file_path, file_name: nil, dataset_name: nil, allow_duplicate: false,
                   title: nil, reference_date: nil, tags: nil, original_path: nil)
      super(file_path, file_name: file_name, dataset_name: dataset_name, allow_duplicate: allow_duplicate)
      @doc_title = ensure_utf8(title).strip.presence
      @reference_date = reference_date
      @tags = ensure_utf8(tags).strip
      @original_path = ensure_utf8(original_path).strip
      @created_document = nil
    end

    protected

    def import_rows(batch)
      ext = File.extname(file_name).downcase
      doc_type = SUPPORTED_EXTS[ext]
      unless doc_type
        raise ImportError, "未対応の資料形式です: #{ext}（.pdf / .xlsx / .csv / .tsv / .json / .txt / .md を指定してください）"
      end

      report_progress("本文を抽出しています")
      body_text = extract_text(doc_type)
      parsed_ref_date = parse_reference_date
      report_progress("原本ファイルを保管しています")
      stored_name = store_uploaded_file(batch, ext)

      @created_document = Document.create!(
        import_batch: batch,
        title: doc_title || File.basename(file_name, ".*"),
        doc_type: doc_type,
        file_path: original_path.presence || file_name,
        stored_file_path: stored_name,
        reference_date: parsed_ref_date,
        body_text: body_text,
        tags: tags.presence || dataset_name.to_s,
        file_updated_at: File.mtime(file_path)
      )

      1
    end

    private

    # ブラウザ標準ビューアでの PDF プレビューや原本ダウンロード用にローカル保管する
    def store_uploaded_file(batch, ext)
      FileUtils.mkdir_p(Document::UPLOADS_DIR)
      stored_name = "#{Time.now.strftime('%Y%m%d%H%M%S')}_b#{batch.id}_#{batch.file_hash[0, 12]}#{ext}"
      dest = File.join(Document::UPLOADS_DIR, stored_name)
      FileUtils.cp(file_path, dest)
      stored_name
    end

    def extract_text(doc_type)
      case doc_type
      when "pdf"
        extract_pdf_text
      when "xlsx"
        extract_xlsx_text
      else
        read_utf8_text(file_path)
      end
    end

    def extract_pdf_text
      reader = PDF::Reader.new(file_path)
      total_pages = reader.page_count
      pages = reader.pages.each_with_index.map do |page, idx|
        report_progress("PDF の本文を抽出しています", done: idx, total: total_pages) if (idx % 10).zero?
        text = ensure_utf8(page.text).strip
        next if text.empty?

        "--- Page #{idx + 1} ---\n#{text}"
      end.compact
      pages.join("\n\n")
    rescue PDF::Reader::MalformedPDFError, PDF::Reader::UnsupportedFeatureError => e
      raise ImportError, "PDF を読み取れませんでした: #{e.message}"
    end

    def extract_xlsx_text
      spreadsheet = Roo::Excelx.new(file_path)
      sections = spreadsheet.sheets.map do |sheet_name|
        sheet = spreadsheet.sheet(sheet_name)
        next if sheet.last_row.nil?

        lines = (1..sheet.last_row).filter_map do |row_idx|
          vals = sheet.row(row_idx).map { |v| v.nil? ? "" : ensure_utf8(v).strip }
          next if vals.all?(&:empty?)

          vals.join("\t")
        end
        next if lines.empty?

        "[Sheet: #{ensure_utf8(sheet_name)}]\n#{lines.join("\n")}"
      end.compact
      sections.join("\n\n")
    end

    def parse_reference_date
      return reference_date if reference_date.is_a?(Date)
      return Date.today if reference_date.to_s.strip.empty?

      Date.parse(reference_date.to_s.strip.tr("/", "-"))
    rescue Date::Error
      Date.today
    end
  end
end
