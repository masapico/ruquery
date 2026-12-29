# frozen_string_literal: true

require "bundler/setup"
require "fileutils"
require "logger"
require "active_record"

module RuQuery
  ROOT = File.expand_path("..", __dir__)

  def self.env
    ENV.fetch("RACK_ENV", "development")
  end

  def self.db_path
    ENV.fetch("RUQUERY_DB") do
      filename = env == "test" ? "test.sqlite3" : "app.sqlite3"
      File.join(ROOT, "db", filename)
    end
  end

  def self.connect_db!
    FileUtils.mkdir_p(File.dirname(db_path))

    ActiveRecord::Base.establish_connection(
      adapter: "sqlite3",
      database: db_path,
      timeout: 5000,
      pragmas: {
        journal_mode: :wal,
        foreign_keys: true,
        synchronous: :normal
      }
    )

    if env == "development" && ENV["SQL_LOG"] == "1"
      ActiveRecord::Base.logger = Logger.new($stdout)
    end
  end

  def self.load_app!
    connect_db!

    %w[models services].each do |dir|
      Dir.glob(File.join(ROOT, dir, "**", "*.rb")).sort.each { |f| require f }
    end

    base_importer = File.join(ROOT, "importers", "base.rb")
    require base_importer if File.exist?(base_importer)
    Dir.glob(File.join(ROOT, "importers", "**", "*.rb")).sort.each do |f|
      next if f == base_importer

      require f
    end
  end
end

RuQuery.load_app!
