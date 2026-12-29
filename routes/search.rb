# frozen_string_literal: true

# ==============================================================================
# routes/search.rb
# ------------------------------------------------------------------------------
# SQLite FTS5 を使った横断検索ルート（/search）。
# Document（資料・メモ）・MiruSnapshot（グラフ・吹き出しコメント）・Metric（定期データ）
# を単一の検索窓から一括検索します。
# ==============================================================================

class RuQueryApp < Sinatra::Base
  get "/search" do
    @page_title = "横断検索"
    @q = params[:q].to_s.strip
    @selected_type = params[:type].to_s.strip.presence
    @flash_notice = session.delete(:flash_notice)

    if @q.present?
      types = @selected_type ? [@selected_type] : nil
      res = Services::SearchIndex.search(@q, types: types, limit: 80)
      @results = res[:results]
      @counts = res[:counts]
      @terms = res[:terms]
      @total_all = @counts.values.sum
    else
      @results = []
      @counts = {}
      @terms = []
      @total_all = 0
    end

    erb :"search/index"
  end

  post "/search/rebuild" do
    count = Services::SearchIndex.rebuild!
    session[:flash_notice] = "FTS5 横断検索インデックスを再構築しました（#{count} 件）。"
    q = params[:q].to_s.strip
    redirect(q.empty? ? "/search" : "/search?q=#{URI.encode_www_form_component(q)}")
  end
end
