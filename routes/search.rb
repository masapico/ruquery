# frozen_string_literal: true

# ==============================================================================
# routes/search.rb
# ------------------------------------------------------------------------------
# SQLite FTS5 を使った横断検索ルート（/search）。
# Document（資料・メモ）・MiruSnapshot（グラフ・吹き出しコメント）・Metric（定期データ）
# を単一の検索窓から一括検索します。
# ==============================================================================

class RuQueryApp < Sinatra::Base
  SEARCH_PER_PAGE = 30

  get "/search" do
    @page_title = "横断検索"
    @q = params[:q].to_s.strip
    @selected_type = params[:type].to_s.strip.presence

    if @q.present?
      types = @selected_type ? [@selected_type] : nil
      requested_page = [params.fetch("page", "1").to_i, 1].max
      res = Services::SearchIndex.search(
        @q,
        types: types,
        limit: SEARCH_PER_PAGE,
        offset: (requested_page - 1) * SEARCH_PER_PAGE
      )
      @counts = res[:counts]
      @total_all = @counts.values.sum
      @filtered_total = @selected_type ? @counts[@selected_type].to_i : @total_all
      @page, @total_pages = page_info(@filtered_total, SEARCH_PER_PAGE)

      if requested_page > @total_pages
        res = Services::SearchIndex.search(
          @q,
          types: types,
          limit: SEARCH_PER_PAGE,
          offset: (@page - 1) * SEARCH_PER_PAGE
        )
      end

      @results = res[:results]
      @terms = res[:terms]
    else
      @results = []
      @counts = {}
      @terms = []
      @total_all = 0
      @filtered_total = 0
      @page = 1
      @total_pages = 1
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
