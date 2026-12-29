# frozen_string_literal: true

class RuQueryApp < Sinatra::Base
  PER_PAGE = 50

  get "/records" do
    @page_title = "データ検索"
    @filters = extract_record_filters(params)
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

  get "/records/export.csv" do
    filters = extract_record_filters(params)
    relation = Metric.filter(filters).chronological
    filename = "ruquery_metrics_#{Date.today.strftime('%Y%m%d')}.csv"

    content_type "text/csv; charset=utf-8"
    attachment filename
    Services::MetricExporter.new(relation).to_csv
  end

  get "/records/export.xlsx" do
    filters = extract_record_filters(params)
    relation = Metric.filter(filters).chronological
    filename = "ruquery_metrics_#{Date.today.strftime('%Y%m%d')}.xlsx"

    content_type "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    attachment filename
    Services::MetricExporter.new(relation).to_xlsx
  end

  private

  def extract_record_filters(raw)
    {
      q: raw["q"].to_s.strip.presence,
      dataset: raw["dataset"].to_s.strip.presence,
      category: raw["category"].to_s.strip.presence,
      from: raw["from"].to_s.strip.presence,
      to: raw["to"].to_s.strip.presence
    }.compact
  end
end
