# frozen_string_literal: true

# ==============================================================================
# routes/logs.rb
# ------------------------------------------------------------------------------
# Phase 4: ログ解析＆検索ビューア（/logs）、プレビュー付きログ取り込み（/logs/import）、
# 保存済み形式プロファイル管理、および CSV エクスポートのルーティング。
# ==============================================================================

class RuQueryApp < Sinatra::Base
  LOGS_PER_PAGE = 50

  # ログ解析 ＆ 検索ビューア
  get "/logs" do
    @page_title = "ログ解析"
    @filters = extract_log_filters(params)
    @granularity = Services::LogAggregator::GRANULARITIES.include?(params[:granularity].to_s) ? params[:granularity].to_s : "hour"
    @components = LogEntry.components
    @log_batches = ImportBatch.where(source_type: "app_log").succeeded.recent.limit(50)
    @topics = Topic.active.recent.limit(50)

    # 横断検索等からのジャンプ用ハイライト
    @highlighted_entry = params[:highlight].to_i.positive? ? LogEntry.find_by(id: params[:highlight].to_i) : nil

    scoped = LogEntry.filter(@filters).recent
    @total_count = scoped.count
    @error_count = scoped.where(level: LogEntry::ERROR_LEVELS).count
    @warn_count = scoped.where(level: "WARN").count
    @error_rate = @total_count.positive? ? ((@error_count.to_f / @total_count) * 100.0).round(1) : 0.0

    @page = [params.fetch("page", "1").to_i, 1].max
    @total_pages = [(@total_count.to_f / LOGS_PER_PAGE).ceil, 1].max
    @page = @total_pages if @page > @total_pages

    @entries = scoped.limit(LOGS_PER_PAGE).offset((@page - 1) * LOGS_PER_PAGE)
    @search_terms = Services::SearchIndex.tokenize_query(@filters[:q])
    @selected_batch = @filters[:batch_id] ? ImportBatch.find_by(id: @filters[:batch_id]) : nil

    erb :"logs/index"
  end

  # プレビュー＆形式定義付きログ取り込み画面
  get "/logs/import" do
    @page_title = "ログ取り込み（プレビュー付き）"
    @log_formats = LogFormat.ordered
    @regex_templates = Services::LogParser::REGEX_TEMPLATES
    @recent_log_batches = ImportBatch.where(source_type: "app_log").recent.limit(20)
    @running_batches = ImportBatch.where(source_type: "app_log").in_progress.recent

    erb :"logs/import"
  end

  # プレビュー確認済み設定でログを取り込み（任意でプロファイル保存）
  post "/logs/import" do
    upload = params[:file]
    unless upload.is_a?(Hash) && upload[:tempfile]
      session[:flash_alert] = "アップロードするログファイルを選択してください。"
      redirect "/logs/import"
    end

    parser_config = build_log_parser_config(params)
    dataset_name = params[:dataset_name].to_s.strip.presence
    allow_duplicate = params[:allow_duplicate] == "1"
    save_format_name = params[:save_format_name].to_s.strip.presence

    # プロファイル保存指定があれば取り込み前にバリデーション＆保存
    if save_format_name && LogFormat::PARSER_TYPES.include?(parser_config[:parser_type])
      fmt = LogFormat.find_or_initialize_by(name: save_format_name)
      fmt.parser_type = parser_config[:parser_type]
      fmt.pattern = parser_config[:pattern].to_s
      fmt.options = parser_config[:options]
      fmt.save!
    end

    importer_options = {
      file_name: upload[:filename],
      dataset_name: dataset_name,
      allow_duplicate: allow_duplicate,
      parser_config: parser_config
    }
    format_msg = save_format_name ? " 形式「#{save_format_name}」を保存しました。" : ""

    if Services::ImportJobRunner.async?(upload[:tempfile].path)
      staged = Services::ImportJobRunner.stage(upload[:tempfile].path, upload[:filename])
      importer = Importers::LogImporter.new(staged, **importer_options)
      batch = Services::ImportJobRunner.start(importer, staged_path: staged)
      session[:flash_notice] = "「#{batch.file_name}」をバックグラウンドで取り込んでいます（Batch ##{batch.id}）。#{format_msg}"
      redirect "/logs/import"
    end

    batch = Importers::LogImporter.new(upload[:tempfile].path, **importer_options).run!
    session[:flash_notice] = "「#{batch.file_name}」から #{batch.record_count} 件のログを取り込みました（Batch ##{batch.id}）。#{format_msg}"
    redirect "/logs?batch_id=#{batch.id}"
  rescue Importers::DuplicateImportError => e
    session[:flash_alert] = e.message
    redirect "/logs/import"
  rescue StandardError => e
    session[:flash_alert] = "ログ取り込みに失敗しました: #{e.message}"
    redirect "/logs/import"
  end

  # 保存済みログ形式プロファイルの削除
  post "/logs/formats/:id/delete" do
    fmt = LogFormat.find_by(id: params[:id])
    if fmt
      name = fmt.name
      fmt.destroy!
      session[:flash_notice] = "ログ形式プロファイル「#{name}」を削除しました。"
    else
      session[:flash_alert] = "指定された形式プロファイルが見つかりませんでした。"
    end
    redirect "/logs/import"
  end

  # 絞り込み結果を UTF-8 (BOM 付き) CSV としてダウンロード
  get "/logs/export.csv" do
    filters = extract_log_filters(params)
    relation = LogEntry.filter(filters).chronological
    filename = "ruquery_logs_#{Date.today.strftime('%Y%m%d')}.csv"

    content_type "text/csv; charset=utf-8"
    attachment filename
    Services::LogExporter.new(relation).to_csv
  end

  private

  def extract_log_filters(raw)
    {
      q: raw["q"].to_s.strip.presence,
      level: raw["level"].to_s.strip.presence,
      component: raw["component"].to_s.strip.presence,
      batch_id: raw["batch_id"].to_i.positive? ? raw["batch_id"].to_i : nil,
      from: raw["from"].to_s.strip.presence,
      to: raw["to"].to_s.strip.presence
    }.compact
  end

  def build_log_parser_config(raw)
    if raw["format_id"].to_i.positive?
      fmt = LogFormat.find_by(id: raw["format_id"].to_i)
      return fmt.to_parser_config if fmt
    end

    parser_type = raw["parser_type"].to_s.strip.presence || "auto"
    pattern = raw["pattern"].to_s
    options = {
      "multiline" => raw["multiline"] != "0",
      "delimiter" => raw["delimiter"].to_s.strip.presence,
      "time_col" => raw["time_col"].to_s.strip.presence,
      "level_col" => raw["level_col"].to_s.strip.presence,
      "component_col" => raw["component_col"].to_s.strip.presence,
      "message_col" => raw["message_col"].to_s.strip.presence,
      "time_regex" => raw["time_regex"].to_s.strip.presence,
      "level_regex" => raw["level_regex"].to_s.strip.presence,
      "component_regex" => raw["component_regex"].to_s.strip.presence,
      "message_regex" => raw["message_regex"].to_s.strip.presence
    }.compact

    { parser_type: parser_type, pattern: pattern, options: options }
  end
end
