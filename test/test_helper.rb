# frozen_string_literal: true

ENV["RACK_ENV"] = "test"

require "minitest/autorun"
require "rack/test"
require "tempfile"
require_relative "../app"

migrations_path = File.join(RuQuery::ROOT, "db", "migrate")
ActiveRecord::Migration.verbose = false
ActiveRecord::MigrationContext.new(migrations_path).migrate

module RuQueryTestHelper
  def setup
    super
    MiruSnapshot.delete_all
    Metric.delete_all
    ImportBatch.delete_all
  end
end
