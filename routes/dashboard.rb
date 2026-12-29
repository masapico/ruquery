# frozen_string_literal: true

# ==============================================================================
# routes/dashboard.rb
# ------------------------------------------------------------------------------
# トップ画面（動的時系列ダッシュボード）のルーティング。
# 実際のグラフデータ取得はフロントの public/js/timeseries.js から /api/timeseries へ
# 非同期 fetch されるため、ここではフィルタ選択肢と初期表示判定だけを渡しています。
# ==============================================================================

class RuQueryApp < Sinatra::Base
  get "/" do
    @page_title = "ダッシュボード"
    @datasets = Metric.datasets
    @categories = Metric.categories
    @has_data = Metric.exists?
    erb :dashboard
  end
end
