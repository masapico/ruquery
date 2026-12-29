# frozen_string_literal: true

# ==============================================================================
# routes/imports.rb
# ------------------------------------------------------------------------------
# ファイルアップロード取り込み（/imports）と履歴管理・バッチ単位削除のルーティング。
# ==============================================================================

class RuQueryApp < Sinatra::Base
  # 取り込みフォーム ＆ 履歴一覧画面
  get "/imports" do
    @page_title = "データ取り込み"
    @importers = Importers::Base.options
    @batches = ImportBatch.recent.limit(100)
    # session.delete で 1 回だけ表示するフラッシュメッセージを取り出す
    @flash_notice = session.delete(:flash_notice)
    @flash_alert = session.delete(:flash_alert)
    erb :"imports/index"
  end

  # ファイルアップロードを受け取り、選択された Importer で取り込みを実行
  post "/imports" do
    upload = params[:file]
    unless upload.is_a?(Hash) && upload[:tempfile]
      session[:flash_alert] = "アップロードするファイル（.csv / .xlsx）を選択してください。"
      redirect "/imports"
    end

    source_type = params[:source_type].presence || "metric_csv_xlsx"
    dataset_name = params[:dataset_name].to_s.strip.presence
    allow_duplicate = params[:allow_duplicate] == "1"

    importer_class = Importers::Base.find(source_type)
    importer = importer_class.new(
      upload[:tempfile].path,
      file_name: upload[:filename],
      dataset_name: dataset_name,
      allow_duplicate: allow_duplicate
    )

    batch = importer.run!
    session[:flash_notice] = "「#{batch.file_name}」から #{batch.record_count} 件を取り込みました（Batch ##{batch.id}）。"
  rescue Importers::DuplicateImportError => e
    session[:flash_alert] = e.message
  rescue StandardError => e
    session[:flash_alert] = "取り込みに失敗しました: #{e.message}"
  ensure
    redirect "/imports" unless response.redirect?
  end

  # 取り込みバッチ単位での削除（ImportBatch の dependent: :destroy により明細も同時削除）
  post "/imports/:id/delete" do
    batch = ImportBatch.find_by(id: params[:id])
    if batch
      name = batch.file_name
      count = batch.metrics.count
      batch.destroy!
      session[:flash_notice] = "Batch ##{params[:id]}（#{name} / #{count} 件）を削除しました。"
    else
      session[:flash_alert] = "指定された取り込みバッチが見つかりませんでした。"
    end
    redirect "/imports"
  end
end
