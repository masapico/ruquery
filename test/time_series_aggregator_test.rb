# frozen_string_literal: true

require_relative "test_helper"

class TimeSeriesAggregatorTest < Minitest::Test
  include RuQueryTestHelper

  def setup
    super
    @batch = ImportBatch.create!(
      source_type: "metric_csv_xlsx",
      file_name: "test.csv",
      file_hash: "abc123",
      status: "success",
      imported_at: Time.current
    )

    # Current period: Dec 1 and Dec 3 (Dec 2 intentionally missing)
    Metric.create!(import_batch: @batch, dataset_name: "売上", recorded_on: Date.new(2026, 12, 1), category: "営業", amount: 100)
    Metric.create!(import_batch: @batch, dataset_name: "売上", recorded_on: Date.new(2026, 12, 1), category: "開発", amount: 50)
    Metric.create!(import_batch: @batch, dataset_name: "売上", recorded_on: Date.new(2026, 12, 3), category: "営業", amount: 200)

    # Previous year same date: 2025-12-01
    Metric.create!(import_batch: @batch, dataset_name: "売上", recorded_on: Date.new(2025, 12, 1), category: "営業", amount: 80)
  end

  def test_zero_fills_missing_days_and_computes_summary
    result = Services::TimeSeriesAggregator.new(
      Metric.all,
      granularity: "day",
      preset: "custom",
      from: "2026-12-01",
      to: "2026-12-03"
    ).call

    assert_equal %w[2026-12-01 2026-12-02 2026-12-03], result[:labels]
    assert_equal [150.0, 0.0, 200.0], result[:datasets].first[:data]
    assert_equal 3, result[:summary][:total_count]
    assert_equal 350.0, result[:summary][:total_amount]
  end

  def test_stacked_moving_average_and_prev_year_comparison
    result = Services::TimeSeriesAggregator.new(
      Metric.all,
      granularity: "day",
      preset: "custom",
      from: "2026-12-01",
      to: "2026-12-03",
      stacked: true,
      moving_average: true,
      compare_prev_year: true
    ).call

    labels = result[:datasets].map { |d| d[:label] }
    assert_includes labels, "営業"
    assert_includes labels, "開発"
    assert_includes labels, "移動平均 (7期間)"
    assert_includes labels, "前年同期"

    prev_year = result[:datasets].find { |d| d[:label] == "前年同期" }
    assert_equal "bar", prev_year[:type]
    assert_equal "prev_year", prev_year[:stack]
    assert_equal [80.0, 0.0, 0.0], prev_year[:data]
  end

  def test_monthly_granularity
    result = Services::TimeSeriesAggregator.new(
      Metric.all,
      granularity: "month",
      preset: "custom",
      from: "2026-11-01",
      to: "2026-12-31"
    ).call

    assert_equal %w[2026-11 2026-12], result[:labels]
    assert_equal [0.0, 350.0], result[:datasets].first[:data]
  end
end
