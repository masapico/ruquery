# frozen_string_literal: true

require_relative "config/environment"
require "rake/testtask"

MIGRATIONS_PATH = File.join(RuQuery::ROOT, "db", "migrate")
SCHEMA_PATH = File.join(RuQuery::ROOT, "db", "schema.rb")

def dump_schema!
  return if RuQuery.env == "test"

  File.open(SCHEMA_PATH, "w:utf-8") do |file|
    ActiveRecord::SchemaDumper.dump(ActiveRecord::Base.connection_pool, file)
  end
end

namespace :db do
  desc "Run pending ActiveRecord migrations"
  task :migrate do
    FileUtils.mkdir_p(MIGRATIONS_PATH)
    context = ActiveRecord::MigrationContext.new(MIGRATIONS_PATH)
    context.migrate
    dump_schema!
    puts "Migrated #{RuQuery.db_path} (version: #{context.current_version})"
  end

  desc "Rollback the last migration (set STEP=n for multiple)"
  task :rollback do
    step = ENV.fetch("STEP", "1").to_i
    context = ActiveRecord::MigrationContext.new(MIGRATIONS_PATH)
    context.rollback(step)
    dump_schema!
    puts "Rolled back #{step} step(s) (version: #{context.current_version})"
  end

  desc "Display migration status"
  task :status do
    FileUtils.mkdir_p(MIGRATIONS_PATH)
    context = ActiveRecord::MigrationContext.new(MIGRATIONS_PATH)
    puts "Database: #{RuQuery.db_path}"
    puts format("%-8s %-16s %s", "Status", "Migration ID", "Migration Name")
    puts "-" * 50
    context.migrations_status.each do |status, version, name|
      puts format("%-8s %-16s %s", status, version, name)
    end
  end

  desc "Drop and recreate the database, then run migrations"
  task :reset do
    ActiveRecord::Base.connection_pool.disconnect!
    [RuQuery.db_path, "#{RuQuery.db_path}-wal", "#{RuQuery.db_path}-shm"].each do |path|
      FileUtils.rm_f(path)
    end
    RuQuery.connect_db!
    Rake::Task["db:migrate"].invoke
  end

  desc "Load seed data from db/seeds.rb"
  task :seed do
    seeds = File.join(RuQuery::ROOT, "db", "seeds.rb")
    if File.exist?(seeds)
      load seeds
      puts "Loaded seeds from #{seeds}"
    else
      puts "No db/seeds.rb found."
    end
  end
end

Rake::TestTask.new(:test) do |t|
  t.libs << "test"
  t.pattern = "test/**/*_test.rb"
  t.warning = false
end

task default: :test
