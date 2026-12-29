# frozen_string_literal: true

# ==============================================================================
# routes/records.rb
# ------------------------------------------------------------------------------
# 明細データの検索・ページネーション一覧（/records）と、
# 現在の絞り込み条件をそのまま反映した CSV / Excel エクスポートのルーティング。
# ==============================================================================

class RuQueryApp < Sinatra::Base
  PER_PAGE = 50

  # 絞り込み検索・一覧画面（ダッシュボードのグラフクリックからもここへ遷移する）
  get "/records" do
    @page_title = "データ検索"
    @filters = extract_record_filters(params)
    @selected_batch = @filters[:batch_id] ? ImportBatch.find_by(id: @filters[:batch_id]) : nil
    @datasets = Metric.datasets
    @categories = Metric.categories(@filters[:dataset])

    scoped = Metric.filter(@filters).recent
    @total_count = scoped.count
    @total_amount = scoped.sum(:amount).to_f

    @page = [params.fetch("page", "1").to_i, 1].max
    @total_pages = [(@total_count.to_f / PER_PAGE).ceil, 1].max
    @page = @total_pages if @page > @total_pages

    @metrics = scoped.limit(PER_PAGE).offset((@page - 1) * PER_PAGE)
    erb :"records/index"
  end

  # 絞り込み結果を UTF-8 (BOM 付き) CSV としてダウンロード
  get "/records/export.csv" do
    filters = extract_record_filters(params)
    relation = Metric.filter(filters).chronological
    filename = "ruquery_metrics_#{Date.today.strftime('%Y%m%d')}.csv"

    content_type "text/csv; charset=utf-8"
    attachment filename
    Services::MetricExporter.new(relation).to_csv
  end

  # 絞り込み結果を Excel (.xlsx) としてダウンロード
  get "/records/export.xlsx" do
    filters = extract_record_filters(params)
    relation = Metric.filter(filters).chronological
    filename = "ruquery_metrics_#{Date.today.strftime('%Y%m%d')}.xlsx"

    content_type "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    attachment filename
    Services::MetricExporter.new(relation).to_xlsx
  end

  private

  # クエリパラメータから空値を除いたフィルタ用ハッシュを組み立てる
  # （Hash#compact は Ruby 2.4+ で導入された nil 値除去メソッド）
  def extract_record_filters(raw)
    {
      q: raw["q"].to_s.strip.presence,
      dataset: raw["dataset"].to_s.strip.presence,
      category: raw["category"].to_s.strip.presence,
      batch_id: raw["batch_id"].to_i.positive? ? raw["batch_id"].to_i : nil,
      from: raw["from"].to_s.strip.presence,
      to: raw["to"].to_s.strip.presence
    }.compact
  end
end
