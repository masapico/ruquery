# frozen_string_literal: true

# ==============================================================================
# routes/miru.rb
# ------------------------------------------------------------------------------
# git submodule（vendor/miru）の Miru 本体を無改造のまま `/miru/` で配信するルート。
# - `/miru/` 配信時のみ CSP の connect-src を 'self' に緩和し、
#   RuQuery 連携ブリッジ（/js/ruquery_miru_bridge.js）を差し込む
# - 静的アセットは許可ディレクトリ（css / js / vendor / learn）のみ安全に配信する
# ==============================================================================

class RuQueryApp < Sinatra::Base
  MIRU_ROOT = File.expand_path(File.join(RuQuery::ROOT, "vendor", "miru"))
  ALLOWED_MIRU_PREFIXES = %w[css/ js/ vendor/ learn/].freeze

  # /miru（末尾スラッシュなし）は相対パス解決のため /miru/ へリダイレクト
  get "/miru" do
    qs = request.query_string
    redirect(qs.empty? ? "/miru/" : "/miru/?#{qs}")
  end

  # Miru の index.html を RuQuery 連携モードで配信
  get "/miru/" do
    index_path = File.join(MIRU_ROOT, "index.html")
    unless File.file?(index_path)
      halt 503, "vendor/miru が見つかりません。`git submodule update --init` を実行してください。"
    end

    html = File.read(index_path, encoding: "UTF-8")
    # RuQuery の同一オリジン API（/api/*）とだけ通信できるよう connect-src を緩和
    html = html.sub("connect-src 'none'", "connect-src 'self'")
    # ブリッジ用 CSS / JS を差し込む
    html = html.sub("</head>", %(<link rel="stylesheet" href="/css/miru_bridge.css">\n</head>))
    html = html.sub("</body>", %(<script src="/js/ruquery_miru_bridge.js" defer></script>\n</body>))

    content_type "text/html; charset=utf-8"
    html
  end

  # vendor/miru 配下の静的アセット（js / css / vendor / learn のみ許可）
  get "/miru/*" do
    rel = params["splat"].first.to_s
    halt 404 unless ALLOWED_MIRU_PREFIXES.any? { |prefix| rel.start_with?(prefix) }

    full_path = File.expand_path(File.join(MIRU_ROOT, rel))
    # パストラバーサル防止: MIRU_ROOT 配下であることを厳密に検証
    halt 404 unless full_path.start_with?("#{MIRU_ROOT}#{File::SEPARATOR}") || full_path.start_with?("#{MIRU_ROOT}/")
    halt 404 unless File.file?(full_path)

    send_file full_path
  end
end
