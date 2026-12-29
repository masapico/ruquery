# frozen_string_literal: true

class RuQueryApp < Sinatra::Base
  get "/" do
    @page_title = "ダッシュボード"
    @datasets = Metric.datasets
    @categories = Metric.categories
    @has_data = Metric.exists?
    erb :dashboard
  end
end
