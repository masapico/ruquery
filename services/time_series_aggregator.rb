# frozen_string_literal: true

require "date"

module Services
  class TimeSeriesAggregator
    GRANULARITIES = %w[day week month].freeze
    PALETTE = [
      "#3e8ed0", "#48c78e", "#f14668", "#ffe08a",
      "#9b59b6", "#e67e22", "#1abc9c", "#34495e"
    ].freeze

    def initialize(relation, granularity: "day", preset: "90d", from: nil, to: nil,
                   stacked: false, moving_average: false, compare_prev_year: false)
      @base_relation = relation
      @granularity = GRANULARITIES.include?(granularity.to_s) ? granularity.to_s : "day"
      @preset = preset.to_s
      @raw_from = from
      @raw_to = to
      @stacked = stacked
      @moving_average = moving_average
      @compare_prev_year = compare_prev_year
    end

    def call
      from_date, to_date = resolve_date_range
      buckets = build_buckets(from_date, to_date)
      scoped = @base_relation.in_period(from_date, to_date)

      # Fetch lightweight tuples [recorded_on, category, amount]
      rows = scoped.pluck(:recorded_on, :category, :amount)

      totals_by_key = Hash.new(0.0)
      by_category = Hash.new { |h, k| h[k] = Hash.new(0.0) }

      rows.each do |recorded_on, category, amount|
        key = bucket_key(recorded_on)
        val = amount.to_f
        totals_by_key[key] += val
        cat_label = category.to_s.strip.empty? ? "(未分類)" : category.to_s
        by_category[cat_label][key] += val
      end

      total_series = buckets.map { |b| totals_by_key[b[:key]].round(2) }
      datasets = build_datasets(buckets, total_series, by_category)

      if @moving_average && buckets.any?
        window = moving_average_window
        datasets << {
          type: "line",
          label: "移動平均 (#{window}期間)",
          data: compute_moving_average(total_series, window),
          borderColor: "#ff9f43",
          backgroundColor: "#ff9f43",
          borderWidth: 2,
          borderDash: [6, 4],
          pointRadius: 0,
          tension: 0.25,
          order: 0
        }
      end

      if @compare_prev_year && buckets.any?
        datasets << build_prev_year_dataset(buckets, from_date, to_date)
      end

      {
        granularity: @granularity,
        from: from_date.iso8601,
        to: to_date.iso8601,
        labels: buckets.map { |b| b[:label] },
        buckets: buckets.map { |b| { from: b[:from].iso8601, to: b[:to].iso8601 } },
        stacked: @stacked,
        datasets: datasets,
        summary: build_summary(rows, from_date, to_date)
      }
    end

    private

    def resolve_date_range
      anchor = @base_relation.maximum(:recorded_on) || Date.today
      min_date = @base_relation.minimum(:recorded_on) || (anchor - 29)

      if @preset == "custom" && (@raw_from.present? || @raw_to.present?)
        from_date = @raw_from.present? ? Date.parse(@raw_from.to_s) : min_date
        to_date = @raw_to.present? ? Date.parse(@raw_to.to_s) : anchor
      else
        to_date = anchor
        from_date = case @preset
                    when "30d" then anchor - 29
                    when "90d" then anchor - 89
                    when "1y"  then (anchor << 12) + 1
                    when "all" then min_date
                    else anchor - 89
                    end
      end

      from_date, to_date = to_date, from_date if from_date > to_date
      [from_date, to_date]
    rescue Date::Error
      [anchor - 89, anchor]
    end

    def bucket_key(date)
      case @granularity
      when "day"
        date
      when "week"
        date - ((date.wday - 1) % 7) # Monday
      when "month"
        Date.new(date.year, date.month, 1)
      end
    end

    def build_buckets(from_date, to_date)
      buckets = []
      cursor = bucket_key(from_date)
      last_key = bucket_key(to_date)

      while cursor <= last_key
        case @granularity
        when "day"
          buckets << { key: cursor, label: cursor.strftime("%Y-%m-%d"), from: cursor, to: cursor }
          cursor += 1
        when "week"
          buckets << { key: cursor, label: cursor.strftime("%Y-%m-%d"), from: cursor, to: cursor + 6 }
          cursor += 7
        when "month"
          month_end = cursor.next_month - 1
          buckets << { key: cursor, label: cursor.strftime("%Y-%m"), from: cursor, to: month_end }
          cursor = cursor.next_month
        end
      end

      buckets
    end

    def build_datasets(buckets, total_series, by_category)
      if @stacked && by_category.any?
        by_category.keys.sort.each_with_index.map do |cat, idx|
          color = PALETTE[idx % PALETTE.size]
          {
            type: "bar",
            label: cat,
            data: buckets.map { |b| by_category[cat][b[:key]].round(2) },
            backgroundColor: "#{color}cc",
            borderColor: color,
            borderWidth: 1,
            stack: "metrics",
            order: 2
          }
        end
      else
        [
          {
            type: "bar",
            label: "合計",
            data: total_series,
            backgroundColor: "#3e8ed0cc",
            borderColor: "#3e8ed0",
            borderWidth: 1,
            order: 2
          }
        ]
      end
    end

    def moving_average_window
      case @granularity
      when "day" then 7
      when "week" then 4
      else 3
      end
    end

    def compute_moving_average(values, window)
      values.each_index.map do |i|
        start_idx = [0, i - window + 1].max
        slice = values[start_idx..i]
        (slice.sum / slice.size.to_f).round(2)
      end
    end

    def build_prev_year_dataset(buckets, from_date, to_date)
      prev_from, prev_to = if @granularity == "week"
                             [from_date - 364, to_date - 364]
                           else
                             [from_date << 12, to_date << 12]
                           end

      prev_rows = @base_relation.in_period(prev_from, prev_to).pluck(:recorded_on, :amount)
      shifted_totals = Hash.new(0.0)

      prev_rows.each do |recorded_on, amount|
        aligned_date = @granularity == "week" ? recorded_on + 364 : (recorded_on >> 12)
        shifted_totals[bucket_key(aligned_date)] += amount.to_f
      end

      {
        type: "line",
        label: "前年同期",
        data: buckets.map { |b| shifted_totals[b[:key]].round(2) },
        borderColor: "#7a7a7a",
        backgroundColor: "#7a7a7a",
        borderWidth: 2,
        pointRadius: 1,
        tension: 0.2,
        order: 1
      }
    end

    def build_summary(rows, from_date, to_date)
      total_count = rows.size
      total_amount = rows.sum { |_, _, amount| amount.to_f }.round(2)
      average_amount = total_count.positive? ? (total_amount / total_count).round(2) : 0.0

      span_days = (to_date - from_date).to_i + 1
      prev_to = from_date - 1
      prev_from = prev_to - span_days + 1
      prev_amount = @base_relation.in_period(prev_from, prev_to).sum(:amount).to_f.round(2)

      diff_rate = if prev_amount.zero?
                    nil
                  else
                    (((total_amount - prev_amount) / prev_amount) * 100.0).round(1)
                  end

      {
        total_count: total_count,
        total_amount: total_amount,
        average_amount: average_amount,
        prev_period_amount: prev_amount,
        diff_rate: diff_rate
      }
    end
  end
end
