# frozen_string_literal: true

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

  enable :sessions
  set :session_secret, ENV.fetch("RUQUERY_SESSION_SECRET", "ruquery_local_session_secret_0123456789abcdef0123456789abcdef0123456789abcdef")

  helpers do
    def h(text)
      Rack::Utils.escape_html(text.to_s)
    end

    def format_number(value)
      return "-" if value.nil?

      num = value.to_f
      str = num == num.to_i ? num.to_i.to_s : format("%.2f", num).sub(/\.?0+\z/, "")
      whole, frac = str.split(".")
      formatted = whole.gsub(/(\d)(?=(\d{3})+(?!\d))/, '\1,')
      frac ? "#{formatted}.#{frac}" : formatted
    end

    def query_suffix(hash)
      clean = hash.reject { |_, v| v.nil? || v.to_s.empty? }
      return "" if clean.empty?

      "?#{URI.encode_www_form(clean)}"
    end

    def nav_active?(prefix)
      return request.path_info == "/" if prefix == "/"

      request.path_info.start_with?(prefix)
    end
  end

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

Dir.glob(File.join(RuQuery::ROOT, "routes", "*.rb")).sort.each { |f| require f }

if __FILE__ == $PROGRAM_NAME
  RuQueryApp.run!
end
