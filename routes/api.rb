# frozen_string_literal: true

class RuQueryApp < Sinatra::Base
  get "/api/timeseries" do
    content_type :json

    relation = Metric.dataset(params[:dataset]).by_category(params[:category])
    aggregator = Services::TimeSeriesAggregator.new(
      relation,
      granularity: params[:granularity].presence || "day",
      preset: params[:preset].presence || "90d",
      from: params[:from],
      to: params[:to],
      stacked: params[:stacked] == "1" || params[:stacked] == "true",
      moving_average: params[:moving_average] == "1" || params[:moving_average] == "true",
      compare_prev_year: params[:compare_prev_year] == "1" || params[:compare_prev_year] == "true"
    )

    aggregator.call.to_json
  end
end
