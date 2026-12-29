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
  # Rack 3 / rack-session 2 系ではシークレット文字列が 64 バイト以上必須
  enable :sessions
  set :session_secret, ENV.fetch("RUQUERY_SESSION_SECRET", "ruquery_local_session_secret_0123456789abcdef0123456789abcdef0123456789abcdef")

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

    # HTML エスケープ後に検索語を <mark> で安全にハイライトする
    def highlight_terms(text, terms)
      escaped = h(text.to_s)
      list = Array(terms).map(&:to_s).reject(&:empty?).sort_by { |t| -t.length }
      return escaped if list.empty?

      pattern = Regexp.union(list.map { |t| h(t) })
      escaped.gsub(pattern) { |m| "<mark>#{m}</mark>" }
    end

    # DADS セレクトボックス用の下向き矢印アイコン
    def dads_select_chevron
      '<svg class="dads-select__chevron" width="16" height="16" viewBox="0 0 24 24" aria-hidden="true">' \
      '<path d="M12 17L3 8L4 7L12 15L20 7L21 8L12 17Z" fill="currentcolor"/></svg>'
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
end

# routes/ 配下の各ルート定義を読み込み、RuQueryApp クラスへルートを追加する
Dir.glob(File.join(RuQuery::ROOT, "routes", "*.rb")).sort.each { |f| require f }

# `bundle exec ruby app.rb` で直接実行された場合のみ Web サーバーを起動する
# （テスト等から require された場合は起動しない）
if __FILE__ == $PROGRAM_NAME
  RuQueryApp.run!
end
