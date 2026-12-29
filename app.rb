# frozen_string_literal: true

# ==============================================================================
# app.rb
# ------------------------------------------------------------------------------
# Sinatra アプリケーション本体（Sinatra::Base を継承したモジュラー形式）。
# 各画面のルーティングは routes/*.rb に分割し、ファイル末尾で読み込んでいます。
# ==============================================================================

require_relative "config/environment"
require "sinatra/base"
require "json"
require "uri"

class RuQueryApp < Sinatra::Base
  set :root, RuQuery::ROOT
  set :public_folder, File.join(RuQuery::ROOT, "public")
  set :views, File.join(RuQuery::ROOT, "views")
  set :server, :puma
  set :bind, ENV.fetch("RUQUERY_BIND", "127.0.0.1")
  set :port, ENV.fetch("RUQUERY_PORT", "4567").to_i
  set :show_exceptions, :after_handler if RuQuery.env == "development"

  # 取り込み完了メッセージ（フラッシュ通知）用に Cookie セッションを有効化
  # シークレットは環境変数 RUQUERY_SESSION_SECRET、未指定時は db/.session_secret を自動生成して使用
  enable :sessions
  set :session_secret, ENV.fetch("RUQUERY_SESSION_SECRET") { RuQuery.session_secret! }

  # ヘッダーのナビゲーション定義（[パス, 表示名]）。メニュー追加・並べ替えはここだけ変更する
  NAV_PRIMARY = [
    ["/", "ダッシュボード"],
    ["/topics", "プロジェクト"],
    ["/tasks", "タスク"],
    ["/documents", "資料・メモ"]
  ].freeze
  NAV_DATA = [
    ["/records", "データ検索・出力"],
    ["/logs", "ログ解析"],
    ["/snapshots", "分析スナップショット"],
    ["/imports", "データ取り込み"]
  ].freeze

  # ERB テンプレート内から呼べる共通ヘルパーメソッド
  helpers do
    # HTML エスケープ（XSS 対策。ERB では <%= h(値) %> のように使う）
    def h(text)
      Rack::Utils.escape_html(text.to_s)
    end

    # 数値を 3 桁カンマ区切りに整形（例: 123456.5 -> "123,456.5", 1000.0 -> "1,000"）
    def format_number(value)
      return "-" if value.nil?

      num = value.to_f
      str = num == num.to_i ? num.to_i.to_s : format("%.2f", num).sub(/\.?0+\z/, "")
      whole, frac = str.split(".")
      formatted = whole.gsub(/(\d)(?=(\d{3})+(?!\d))/, '\1,')
      frac ? "#{formatted}.#{frac}" : formatted
    end

    # フィルタ条件のハッシュを "?q=...&dataset=..." 形式のクエリ文字列へ変換
    def query_suffix(hash)
      clean = hash.reject { |_, v| v.nil? || v.to_s.empty? }
      return "" if clean.empty?

      "?#{URI.encode_www_form(clean)}"
    end

    # ナビゲーションバーの現在地ハイライト判定
    def nav_active?(prefix)
      return request.path_info == "/" if prefix == "/"

      request.path_info.start_with?(prefix)
    end

    # 検索語を大文字・小文字を区別せず <mark> で安全にハイライトする
    # （生テキスト上でマッチさせてから各断片を HTML エスケープするため、&amp; 等のエンティティを壊さない）
    def highlight_terms(text, terms)
      raw = text.to_s
      list = Array(terms).map(&:to_s).reject(&:empty?).uniq.sort_by { |t| -t.length }
      return h(raw) if list.empty?

      pattern = Regexp.new(list.map { |t| Regexp.escape(t) }.join("|"), Regexp::IGNORECASE)
      result = +""
      last_idx = 0

      raw.scan(pattern) do
        m = Regexp.last_match
        result << h(raw[last_idx...m.begin(0)])
        result << "<mark>#{h(m[0])}</mark>"
        last_idx = m.end(0)
      end
      result << h(raw[last_idx..])
      result
    end

    # DADS セレクトボックス用の下向き矢印アイコン
    def dads_select_chevron
      '<svg class="dads-select__chevron" width="16" height="16" viewBox="0 0 24 24" aria-hidden="true">' \
      '<path d="M12 17L3 8L4 7L12 15L20 7L21 8L12 17Z" fill="currentcolor"/></svg>'
    end

    # レイアウトで 1 回だけ表示するフラッシュメッセージを取り出す。
    # ルート側で @flash_alert 等を直接代入している場合（フォーム再表示時）はそちらを優先する
    def take_flash!
      notice = session.delete(:flash_notice)
      alert = session.delete(:flash_alert)
      @flash_notice ||= notice
      @flash_alert ||= alert
    end

    # return_to パラメータが同一オリジン内の相対パスである場合のみ採用する（オープンリダイレクト対策）
    def safe_return_to(fallback)
      path = params[:return_to].to_s.strip
      return fallback unless path.start_with?("/")
      return fallback if path.start_with?("//", "/\\")

      path
    end

    # 日付文字列を Date に変換する。空欄なら blank、解釈できなければ invalid を返す
    def parse_date_param(value, blank: nil, invalid: nil)
      str = value.to_s.strip
      return blank if str.empty?

      Date.parse(str.tr("/", "-"))
    rescue Date::Error
      invalid
    end

    # 件数と 1 ページあたり件数から [現在ページ, 総ページ数] を返す（範囲外のページ番号は丸める）
    def page_info(total_count, per_page)
      total_pages = [(total_count.to_f / per_page).ceil, 1].max
      page = params.fetch("page", "1").to_i.clamp(1, total_pages)
      [page, total_pages]
    end

    # ページネーション部品を描画する
    def pagination_nav(base_path, query, page, total_pages)
      erb :_pagination, layout: false,
                        locals: { base_path: base_path, query: query, page: page, total_pages: total_pages }
    end
  end

  # 疎通・バージョン確認用の軽量ヘルスチェック API
  get "/health" do
    content_type :json
    {
      status: "ok",
      ruby: RUBY_VERSION,
      activerecord: ActiveRecord.version.to_s,
      sqlite: ActiveRecord::Base.connection.select_value("SELECT sqlite_version()")
    }.to_json
  end

  # 404: API は JSON、画面はレイアウト付きのエラーページを返す
  not_found do
    detail = Array(response.body).join.to_s
    detail = "" if detail.include?("<")

    if request.path_info.start_with?("/api/")
      content_type :json
      next detail if detail.start_with?("{")

      next({ error: detail.presence || "Not Found" }.to_json)
    end

    @page_title = "ページが見つかりません"
    erb :error, locals: {
      code: 404,
      heading: "ページが見つかりません",
      message: "お探しのページは削除されたか、URL が間違っている可能性があります。",
      detail: detail
    }
  end

  # 500: 予期しない例外（development ではスタックトレース表示を優先）
  error StandardError do
    err = env["sinatra.error"]
    warn "[RuQuery] #{err.class}: #{err.message}\n#{Array(err.backtrace).first(10).join("\n")}" if err

    if request.path_info.start_with?("/api/")
      content_type :json
      next({ error: err&.message.to_s }.to_json)
    end

    @page_title = "エラー"
    erb :error, locals: {
      code: 500,
      heading: "予期しないエラーが発生しました",
      message: "操作をやり直しても解決しない場合は、コンソールウィンドウのエラー内容を管理者へ連絡してください。",
      detail: err&.message.to_s
    }
  end
end

# routes/ 配下の各ルート定義を読み込み、RuQueryApp クラスへルートを追加する
Dir.glob(File.join(RuQuery::ROOT, "routes", "*.rb")).sort.each { |f| require f }

# `bundle exec ruby app.rb` で直接実行された場合のみ Web サーバーを起動する
# （テスト等から require された場合は起動しない）
if __FILE__ == $PROGRAM_NAME
  # 前回の異常終了などで処理中のまま残った取り込みバッチを「中断」として失敗扱いにする
  ImportBatch.fail_interrupted!
  RuQueryApp.run!
end
