# frozen_string_literal: true

require_relative "config/environment"
require "sinatra/base"
require "json"

class RuQueryApp < Sinatra::Base
  set :root, RuQuery::ROOT
  set :public_folder, File.join(RuQuery::ROOT, "public")
  set :views, File.join(RuQuery::ROOT, "views")
  set :server, :puma
  set :bind, ENV.fetch("RUQUERY_BIND", "127.0.0.1")
  set :port, ENV.fetch("RUQUERY_PORT", "4567").to_i
  set :show_exceptions, :after_handler if RuQuery.env == "development"

  helpers do
    def h(text)
      Rack::Utils.escape_html(text.to_s)
    end
  end

  get "/" do
    @ruby_version = RUBY_DESCRIPTION
    @ar_version = ActiveRecord.version.to_s
    @sqlite_version = ActiveRecord::Base.connection.select_value("SELECT sqlite_version()")
    @db_path = RuQuery.db_path
    erb :index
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
