# frozen_string_literal: true

# ==============================================================================
# services/log_aggregator.rb
# ------------------------------------------------------------------------------
# ログの時間帯別・レベル別件数を集計し、Chart.js の積み上げ棒グラフ用 JSON を生成。
# 10秒 / 1分 / 5分 / 10分 / 1時間 / 日別 の 6 段階粒度に対応し、
# 欠損時間帯の 0 埋めと、棒クリック時のドリルダウン用 from/to 境界を返します。
# ==============================================================================

module Services
  class LogAggregator
    GRANULARITIES = %w[10sec 1min 5min 10min hour day].freeze
    STEP_SECONDS = {
      "10sec" => 10,
      "1min" => 60,
      "5min" => 300,
      "10min" => 600,
      "hour" => 3600,
      "day" => 86_400
    }.freeze

    SERIES_LEVELS = %w[FATAL ERROR WARN INFO DEBUG UNKNOWN].freeze
    MAX_BUCKETS = 360

    def initialize(relation, granularity: "hour")
      @relation = relation
      @requested_granularity = GRANULARITIES.include?(granularity.to_s) ? granularity.to_s : "hour"
    end

    def call
      rows = @relation.pluck(:occurred_at, :level)
      total_count = rows.size
      error_count = rows.count { |_, lv| LogEntry::ERROR_LEVELS.include?(lv) }
      warn_count = rows.count { |_, lv| lv == "WARN" }
      error_rate = total_count.positive? ? ((error_count.to_f / total_count) * 100.0).round(1) : 0.0

      if rows.empty?
        return {
          granularity: @requested_granularity,
          requested_granularity: @requested_granularity,
          labels: [],
          buckets: [],
          datasets: [],
          summary: {
            total_count: 0,
            error_count: 0,
            warn_count: 0,
            error_rate: 0.0
          }
        }
      end

      times = rows.map { |t, _| t&.getlocal }.compact
      min_time = times.min
      max_time = times.max
      granularity = resolve_safe_granularity(min_time, max_time, @requested_granularity)
      same_day = min_time.to_date == max_time.to_date

      buckets = build_buckets(min_time, max_time, granularity, same_day: same_day)
      counts = Hash.new { |h, k| h[k] = Hash.new(0) }

      rows.each do |occurred_at, level|
        next unless occurred_at

        key = bucket_key(occurred_at.getlocal, granularity)
        counts[key][level] += 1
      end

      present_levels = SERIES_LEVELS.select { |lv| rows.any? { |_, l| l == lv } }
      datasets = present_levels.map do |lv|
        {
          label: lv,
          level: lv,
          data: buckets.map { |b| counts[b[:key]][lv] }
        }
      end

      {
        granularity: granularity,
        requested_granularity: @requested_granularity,
        labels: buckets.map { |b| b[:label] },
        buckets: buckets.map { |b| { label: b[:label], from: b[:from], to: b[:to] } },
        datasets: datasets,
        summary: {
          total_count: total_count,
          error_count: error_count,
          warn_count: warn_count,
          error_rate: error_rate
        }
      }
    end

    private

    # バケット数が MAX_BUCKETS を超える場合、順に粗い粒度へ安全にフォールバックする
    def resolve_safe_granularity(min_time, max_time, requested)
      span_sec = (max_time - min_time).to_f
      start_idx = GRANULARITIES.index(requested) || 4

      GRANULARITIES[start_idx..].each do |g|
        return g if g == "day"
        return g if (span_sec / STEP_SECONDS[g].to_f) <= MAX_BUCKETS
      end
      "day"
    end

    def build_buckets(min_time, max_time, granularity, same_day:)
      buckets = []
      cursor = floor_time(min_time, granularity)
      last_start = floor_time(max_time, granularity)

      while cursor <= last_start
        next_cursor = advance_time(cursor, granularity)
        bucket_end = next_cursor - 1
        buckets << {
          key: bucket_key(cursor, granularity),
          label: bucket_label(cursor, granularity, same_day: same_day),
          from: cursor.strftime("%Y-%m-%dT%H:%M:%S"),
          to: bucket_end.strftime("%Y-%m-%dT%H:%M:%S")
        }
        cursor = next_cursor
        break if buckets.size >= 1000
      end

      buckets
    end

    def floor_time(t, granularity)
      lt = t.getlocal
      case granularity
      when "10sec"
        Time.local(lt.year, lt.month, lt.day, lt.hour, lt.min, (lt.sec / 10) * 10)
      when "1min"
        Time.local(lt.year, lt.month, lt.day, lt.hour, lt.min, 0)
      when "5min"
        Time.local(lt.year, lt.month, lt.day, lt.hour, (lt.min / 5) * 5, 0)
      when "10min"
        Time.local(lt.year, lt.month, lt.day, lt.hour, (lt.min / 10) * 10, 0)
      when "hour"
        Time.local(lt.year, lt.month, lt.day, lt.hour, 0, 0)
      else # "day"
        Time.local(lt.year, lt.month, lt.day, 0, 0, 0)
      end
    end

    def advance_time(t, granularity)
      if granularity == "day"
        d = t.to_date + 1
        Time.local(d.year, d.month, d.day, 0, 0, 0)
      else
        t + STEP_SECONDS.fetch(granularity, 3600)
      end
    end

    def bucket_key(t, granularity)
      case granularity
      when "10sec"
        format("%04d-%02d-%02d %02d:%02d:%02d", t.year, t.month, t.day, t.hour, t.min, (t.sec / 10) * 10)
      when "1min"
        t.strftime("%Y-%m-%d %H:%M")
      when "5min"
        format("%04d-%02d-%02d %02d:%02d", t.year, t.month, t.day, t.hour, (t.min / 5) * 5)
      when "10min"
        format("%04d-%02d-%02d %02d:%02d", t.year, t.month, t.day, t.hour, (t.min / 10) * 10)
      when "hour"
        t.strftime("%Y-%m-%d %H:00")
      else
        t.strftime("%Y-%m-%d")
      end
    end

    def bucket_label(t, granularity, same_day:)
      case granularity
      when "10sec"
        sec = (t.sec / 10) * 10
        same_day ? format("%02d:%02d:%02d", t.hour, t.min, sec) : format("%02d/%02d %02d:%02d:%02d", t.month, t.day, t.hour, t.min, sec)
      when "1min"
        same_day ? t.strftime("%H:%M") : t.strftime("%m/%d %H:%M")
      when "5min"
        m = (t.min / 5) * 5
        same_day ? format("%02d:%02d", t.hour, m) : format("%02d/%02d %02d:%02d", t.month, t.day, t.hour, m)
      when "10min"
        m = (t.min / 10) * 10
        same_day ? format("%02d:%02d", t.hour, m) : format("%02d/%02d %02d:%02d", t.month, t.day, t.hour, m)
      when "hour"
        t.strftime("%m/%d %H:00")
      else
        t.strftime("%Y-%m-%d")
      end
    end
  end
end
