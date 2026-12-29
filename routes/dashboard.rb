# frozen_string_literal: true

# ==============================================================================
# routes/dashboard.rb
# ------------------------------------------------------------------------------
# トップ画面（カスタマイズ可能なウィジェット型ダッシュボード: /）と
# 従来のフル操作・時系列エクスプローラー（/explorer）、およびウィジェット管理ルート。
# ==============================================================================

class RuQueryApp < Sinatra::Base
  get "/" do
    @page_title = "ダッシュボード"
    @edit_mode = params[:edit] == "1"
    DashboardWidget.seed_defaults! if !@edit_mode && DashboardWidget.count.zero?

    @widgets = DashboardWidget.ordered.to_a
    @has_data = Metric.exists?
    @flash_notice = session.delete(:flash_notice)
    @flash_alert = session.delete(:flash_alert)

    erb :dashboard
  end

  # 従来のフル操作・時系列エクスプローラー
  get "/explorer" do
    @page_title = "時系列エクスプローラー"
    @datasets = Metric.datasets
    @categories = Metric.categories
    @has_data = Metric.exists?
    erb :explorer
  end

  get "/widgets/new" do
    @page_title = "ウィジェットを追加"
    @widget = DashboardWidget.new(
      widget_type: DashboardWidget::WIDGET_TYPES.include?(params[:type]) ? params[:type] : "kpi_metric",
      width: "half",
      config: {}
    )
    @form_action = "/widgets"
    load_widget_form_options
    erb :"widgets/form"
  end

  post "/widgets" do
    widget = DashboardWidget.new(
      title: params[:title].to_s.strip,
      widget_type: params[:widget_type].to_s.strip,
      width: DashboardWidget::WIDTHS.include?(params[:width]) ? params[:width] : "half",
      config: extract_widget_config(params)
    )

    if widget.save
      session[:flash_notice] = "ウィジェット「#{widget.title}」を追加しました。"
      redirect "/?edit=1"
    else
      @page_title = "ウィジェットを追加"
      @widget = widget
      @form_action = "/widgets"
      @flash_alert = "保存に失敗しました: #{widget.errors.full_messages.join(', ')}"
      load_widget_form_options
      erb :"widgets/form"
    end
  end

  get "/widgets/:id/edit" do
    @widget = DashboardWidget.find_by(id: params[:id])
    halt 404, "Widget not found" unless @widget

    @page_title = "ウィジェットを編集"
    @form_action = "/widgets/#{@widget.id}/update"
    load_widget_form_options
    erb :"widgets/form"
  end

  post "/widgets/:id/update" do
    widget = DashboardWidget.find_by(id: params[:id])
    halt 404, "Widget not found" unless widget

    if widget.update(
      title: params[:title].to_s.strip,
      widget_type: params[:widget_type].to_s.strip,
      width: DashboardWidget::WIDTHS.include?(params[:width]) ? params[:width] : widget.width,
      config: extract_widget_config(params)
    )
      session[:flash_notice] = "ウィジェット「#{widget.title}」を更新しました。"
      redirect "/?edit=1"
    else
      @page_title = "ウィジェットを編集"
      @widget = widget
      @form_action = "/widgets/#{widget.id}/update"
      @flash_alert = "更新に失敗しました: #{widget.errors.full_messages.join(', ')}"
      load_widget_form_options
      erb :"widgets/form"
    end
  end

  post "/widgets/:id/move" do
    widget = DashboardWidget.find_by(id: params[:id])
    halt 404, "Widget not found" unless widget

    widget.move!(params[:direction])
    redirect "/?edit=1"
  end

  post "/widgets/:id/toggle_width" do
    widget = DashboardWidget.find_by(id: params[:id])
    halt 404, "Widget not found" unless widget

    widget.toggle_width!
    redirect "/?edit=1"
  end

  post "/widgets/:id/delete" do
    widget = DashboardWidget.find_by(id: params[:id])
    if widget
      title = widget.title
      widget.destroy!
      session[:flash_notice] = "ウィジェット「#{title}」を削除しました。"
    end
    redirect "/?edit=1"
  end

  post "/widgets/reset_defaults" do
    DashboardWidget.delete_all
    DashboardWidget.seed_defaults!
    session[:flash_notice] = "ダッシュボードを初期プリセットに戻しました。"
    redirect "/"
  end

  private

  def load_widget_form_options
    @datasets = Metric.datasets
    @categories = Metric.categories
    @topics = Topic.active.recent
    @snapshots = MiruSnapshot.recent.limit(100)
    @doc_tags = Document.all_tags
  end

  def extract_widget_config(raw)
    cfg = {}
    %w[
      dataset category preset metric_kind granularity
      stacked moving_average compare_prev_year
      status topic_id limit snapshot_id doc_type tag
    ].each do |key|
      val = raw["cfg_#{key}"].to_s.strip
      cfg[key] = val unless val.empty?
    end
    cfg
  end
end
