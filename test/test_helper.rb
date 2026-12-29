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
    DashboardWidget.delete_all
    Task.delete_all
    EvidenceLink.delete_all
    TopicItem.delete_all
    Topic.delete_all
    Document.delete_all
    MiruSnapshot.delete_all
    LogEntry.delete_all
    LogFormat.delete_all
    Metric.delete_all
    ImportBatch.delete_all
    ActiveRecord::Base.connection.execute("DELETE FROM search_entries")
  end
end
