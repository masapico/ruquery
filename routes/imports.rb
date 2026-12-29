# frozen_string_literal: true

# ==============================================================================
# routes/imports.rb
# ------------------------------------------------------------------------------
# ファイルアップロード取り込み（/imports）と履歴管理・バッチ単位削除のルーティング。
# 一定サイズ以上のファイルは Services::ImportJobRunner でバックグラウンド取り込みし、
# 進捗は /api/imports/:id/status をポーリングして画面に表示します。
# ==============================================================================

class RuQueryApp < Sinatra::Base
  # 取り込みフォーム ＆ 履歴一覧画面
  get "/imports" do
    @page_title = "データ取り込み"
    @importers = Importers::Base.options
    @batches = ImportBatch.recent.limit(100).to_a
    doc_batch_ids = @batches.select { |b| b.source_type == "document_file" }.map(&:id)
    @batch_documents = doc_batch_ids.any? ? Document.where(import_batch_id: doc_batch_ids).index_by(&:import_batch_id) : {}

    last_id = session.delete(:last_imported_batch_id)
    @last_imported_batch = last_id ? ImportBatch.find_by(id: last_id) : nil
    @last_imported_doc = if @last_imported_batch&.source_type == "document_file"
                           @batch_documents[@last_imported_batch.id] || @last_imported_batch.documents.first
                         end

    @running_batches = ImportBatch.in_progress.recent
    erb :"imports/index"
  end

  # ファイルアップロードを受け取り、選択された Importer で取り込みを実行
  post "/imports" do
    upload = params[:file]
    unless upload.is_a?(Hash) && upload[:tempfile]
      session[:flash_alert] = "アップロードするファイルを選択してください。"
      redirect "/imports"
    end

    source_type = params[:source_type].presence || "metric_csv_xlsx"
    importer_class = Importers::Base.find(source_type)
    options = {
      file_name: upload[:filename],
      dataset_name: params[:dataset_name].to_s.strip.presence,
      allow_duplicate: params[:allow_duplicate] == "1"
    }

    if Services::ImportJobRunner.async?(upload[:tempfile].path)
      staged = Services::ImportJobRunner.stage(upload[:tempfile].path, upload[:filename])
      batch = Services::ImportJobRunner.start(importer_class.new(staged, **options), staged_path: staged)
      session[:flash_notice] = "「#{batch.file_name}」をバックグラウンドで取り込んでいます（Batch ##{batch.id}）。" \
                               "進捗はこの画面に表示されます。ほかの画面へ移動しても処理は続きます。"
    else
      batch = importer_class.new(upload[:tempfile].path, **options).run!
      session[:last_imported_batch_id] = batch.id
      session[:flash_notice] = "「#{batch.file_name}」から #{batch.record_count} 件を取り込みました（Batch ##{batch.id}）。"
    end
  rescue Importers::DuplicateImportError => e
    session[:flash_alert] = e.message
  rescue StandardError => e
    session[:flash_alert] = "取り込みに失敗しました: #{e.message}"
  ensure
    redirect "/imports" unless response.redirect?
  end

  # 取り込みバッチ単位での削除（ImportBatch の dependent 設定により明細も同時削除）
  post "/imports/:id/delete" do
    batch = ImportBatch.find_by(id: params[:id])
    if batch&.pending? && Services::ImportJobRunner.running?(batch.id)
      session[:flash_alert] = "Batch ##{batch.id} は取り込み中のため削除できません。完了してから削除してください。"
    elsif batch
      name = batch.file_name
      count = batch.record_count
      batch.destroy!
      session[:flash_notice] = "Batch ##{params[:id]}（#{name} / #{count} 件）を削除しました。"
    else
      session[:flash_alert] = "指定された取り込みバッチが見つかりませんでした。"
    end
    redirect "/imports"
  end

  # バックグラウンド取り込みの進捗（JSON）
  get "/api/imports/:id/status" do
    content_type :json
    batch = ImportBatch.find_by(id: params[:id])
    halt 404, { error: "Import batch not found" }.to_json unless batch

    Services::ImportJobRunner.status_payload(batch).to_json
  end
end
