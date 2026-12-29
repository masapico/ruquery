# frozen_string_literal: true

# ==============================================================================
# routes/documents.rb
# ------------------------------------------------------------------------------
# 非構造化資料（PDF / Excel / テキスト / Markdown）の取り込み・閲覧・編集と、
# 簡易メモ（doc_type: "note"）の作成・管理ルート。
# ==============================================================================

class RuQueryApp < Sinatra::Base
  get "/documents" do
    @page_title = "資料・メモ"
    @filters = {
      q: params[:q].to_s.strip.presence,
      doc_type: params[:doc_type].to_s.strip.presence,
      tag: params[:tag].to_s.strip.presence,
      from: params[:from].to_s.strip.presence,
      to: params[:to].to_s.strip.presence
    }.compact

    @documents = Document.recent
                         .search(@filters[:q])
                         .by_type(@filters[:doc_type])
                         .by_tag(@filters[:tag])
                         .in_period(@filters[:from], @filters[:to])
                         .limit(100)
    @all_tags = Document.all_tags
    @flash_notice = session.delete(:flash_notice)
    @flash_alert = session.delete(:flash_alert)

    erb :"documents/index"
  end

  # PDF / Excel / テキスト / Markdown ファイルをアップロードして本文抽出＆登録
  post "/documents/upload" do
    upload = params[:file]
    unless upload.is_a?(Hash) && upload[:tempfile]
      session[:flash_alert] = "登録するファイル（.pdf / .xlsx / .txt / .md / .csv）を選択してください。"
      redirect "/documents"
    end

    importer = Importers::DocumentImporter.new(
      upload[:tempfile].path,
      file_name: upload[:filename],
      allow_duplicate: params[:allow_duplicate] == "1",
      title: params[:title],
      reference_date: params[:reference_date],
      tags: params[:tags],
      original_path: params[:file_path]
    )

    importer.run!
    doc = importer.created_document
    session[:flash_notice] = "資料「#{doc.title}」を取り込みました（#{doc.body_text.length} 文字抽出）。"
    redirect "/documents/#{doc.id}"
  rescue Importers::DuplicateImportError => e
    session[:flash_alert] = e.message
    redirect "/documents"
  rescue StandardError => e
    session[:flash_alert] = "資料の取り込みに失敗しました: #{e.message}"
    redirect "/documents"
  end

  # 画面から直接メモ（doc_type: "note"）を作成
  post "/documents/notes" do
    ref_date = begin
      params[:reference_date].to_s.strip.present? ? Date.parse(params[:reference_date].to_s.strip) : Date.today
    rescue Date::Error
      Date.today
    end

    doc = Document.new(
      title: params[:title].to_s.strip,
      doc_type: "note",
      reference_date: ref_date,
      tags: params[:tags].to_s.strip,
      file_path: params[:file_path].to_s.strip,
      body_text: params[:body_text].to_s
    )

    if doc.save
      session[:flash_notice] = "メモ「#{doc.title}」を保存しました。"
      redirect "/documents/#{doc.id}"
    else
      session[:flash_alert] = "保存に失敗しました: #{doc.errors.full_messages.join(', ')}"
      redirect "/documents"
    end
  end

  get "/documents/:id" do
    @document = Document.find_by(id: params[:id])
    halt 404, "Document not found" unless @document

    @page_title = @document.title
    @flash_notice = session.delete(:flash_notice)
    @flash_alert = session.delete(:flash_alert)

    @q = params[:q].to_s.strip
    @terms = Services::SearchIndex.tokenize_query(@q)
    @compact = params[:compact] != "0"
    @pdf_page = [params.fetch("page", "1").to_i, 1].max

    # 検索語がある場合はヒット箇所をすぐ見せるためテキストタブ、それ以外は PDF があれば PDF タブを初期表示
    @active_view = if %w[pdf text].include?(params[:view])
                     params[:view]
                   elsif @terms.any? || !@document.pdf_previewable?
                     "text"
                   else
                     "pdf"
                   end

    @all_pages = @document.parsed_pages(compact: @compact)
    @total_pages_count = @all_pages.size

    if @terms.any?
      @matched_pages = @all_pages.select do |pg|
        down = pg[:text].downcase
        @terms.all? { |t| down.include?(t.downcase) }
      end
      @visible_pages = @matched_pages.first(50)
      @text_page = 1
      @text_total_pages = 1
    else
      per_chunk = 20
      @matched_pages = @all_pages
      @text_total_pages = [(@all_pages.size.to_f / per_chunk).ceil, 1].max
      @text_page = [[params.fetch("tpage", "1").to_i, 1].max, @text_total_pages].min
      @visible_pages = @all_pages.slice((@text_page - 1) * per_chunk, per_chunk) || []
    end

    @evidence_links = @document.evidence_links.includes(:miru_snapshot).recent
    @doc_topics = @document.topics.recent
    @doc_tasks = @document.tasks.ordered
    @active_topics = Topic.active.recent

    erb :"documents/show"
  end

  # ローカル保管した原本ファイル（PDF 等）をブラウザ標準ビューア向けに inline 配信
  get "/documents/:id/raw" do
    doc = Document.find_by(id: params[:id])
    halt 404, "Document not found" unless doc

    full_path = doc.stored_file_full_path
    halt 404, "Stored file not found" unless full_path

    mime = case doc.doc_type
           when "pdf" then "application/pdf"
           when "xlsx" then "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
           when "csv" then "text/csv; charset=utf-8"
           else "text/plain; charset=utf-8"
           end

    content_type mime
    headers["Content-Disposition"] = "inline"
    send_file full_path
  end

  post "/documents/:id/update" do
    doc = Document.find_by(id: params[:id])
    halt 404, "Document not found" unless doc

    ref_date = begin
      params[:reference_date].to_s.strip.present? ? Date.parse(params[:reference_date].to_s.strip) : nil
    rescue Date::Error
      doc.reference_date
    end

    attrs = {
      title: params[:title].to_s.strip,
      reference_date: ref_date,
      tags: params[:tags].to_s.strip,
      file_path: params[:file_path].to_s.strip
    }
    attrs[:body_text] = params[:body_text].to_s if params.key?("body_text")

    if doc.update(attrs)
      session[:flash_notice] = "「#{doc.title}」を更新しました。"
    else
      session[:flash_alert] = "更新に失敗しました: #{doc.errors.full_messages.join(', ')}"
    end
    redirect "/documents/#{doc.id}"
  end

  post "/documents/:id/delete" do
    doc = Document.find_by(id: params[:id])
    if doc
      title = doc.title
      doc.destroy!
      session[:flash_notice] = "資料「#{title}」を削除しました。"
    else
      session[:flash_alert] = "指定された資料が見つかりませんでした。"
    end
    redirect "/documents"
  end
end
