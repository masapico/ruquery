# frozen_string_literal: true

# ==============================================================================
# services/time_series_aggregator.rb
# ------------------------------------------------------------------------------
# Chart.js 向けの時系列集計データ（JSON 用 Hash）を組み立てるサービスクラス。
# - 日別 / 週別 / 月別の粒度切替
# - データが存在しない日・週・月の 0 埋め補完
# - カテゴリ別積み上げ / 移動平均線 / 前年同期比較の重ね合わせ
# - サマリーカード用の件数・合計・平均・前期比の算出
# を担当します（Phase 2 のログ解析でも再利用できる設計です）。
# ==============================================================================

require "date"

module Services
  class TimeSeriesAggregator
    GRANULARITIES = %w[day week month].freeze

    # カテゴリ積み上げ時に順番に割り当てるカラーパレット（移動平均線・前年同期線と被らない色相）
    PALETTE = [
      "#c02832", "#2563eb", "#059669", "#d97706",
      "#7c3aed", "#0891b2", "#db2777", "#65a30d"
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

    # 集計を実行し、Chart.js がそのまま描画できる構造の Hash を返す
    def call
      from_date, to_date = resolve_date_range
      buckets = build_buckets(from_date, to_date)
      scoped = @base_relation.in_period(from_date, to_date)

      # ActiveRecord オブジェクトを全件生成せず、必要 3 列だけ軽量配列で取得（pluck）
      rows = scoped.pluck(:recorded_on, :category, :amount)

      # Hash.new(0.0) で未登録キーの初期値を 0.0 にする（Ruby の定番イディオム）
      totals_by_key = Hash.new(0.0)
      by_category = Hash.new { |h, k| h[k] = Hash.new(0.0) }

      rows.each do |recorded_on, category, amount|
        key = bucket_key(recorded_on)
        val = amount.to_f
        totals_by_key[key] += val
        cat_label = category.to_s.strip.empty? ? "(未分類)" : category.to_s
        by_category[cat_label][key] += val
      end

      # 欠損期間も buckets 基準で配列化することで自動的に 0 埋めされる
      total_series = buckets.map { |b| totals_by_key[b[:key]].round(2) }
      datasets = build_datasets(buckets, total_series, by_category)

      if @moving_average && buckets.any?
        window = moving_average_window
        datasets << {
          type: "line",
          label: "移動平均 (#{window}期間)",
          data: compute_moving_average(total_series, window),
          borderColor: "#111827",
          backgroundColor: "#111827",
          borderWidth: 2.5,
          borderDash: [6, 4],
          pointRadius: 0,
          tension: 0.25,
          order: 0 # 棒グラフより前面に描画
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
        # グラフ上の棒をクリックした際に /records へ絞り込み遷移するための期間メタ情報
        buckets: buckets.map { |b| { from: b[:from].iso8601, to: b[:to].iso8601 } },
        stacked: @stacked,
        datasets: datasets,
        summary: build_summary(rows, from_date, to_date)
      }
    end

    private

    # プリセット（30d / 90d / 1y / all）または任意期間から開始日・終了日を決定
    # 終端は「対象データの最新日（データが無ければ今日）」を基準にするため、過去データでも空にならない
    def resolve_date_range
      anchor = @base_relation.maximum(:recorded_on) || Date.today
      min_date = @base_relation.minimum(:recorded_on) || (anchor - 29)

      if @preset == "custom" && (@raw_from.present? || @raw_to.present?)
        from_date = @raw_from.present? ? Date.parse(@raw_from.to_s) : min_date
        to_date = @raw_to.present? ? Date.parse(@raw_to.to_s) : anchor
      else
        to_date = anchor
        # Date#<< n は「n ヶ月前」を返す Ruby 標準の Date メソッド（うるう年・月末も自動補正）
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

    # 日付を粒度ごとのバケット代表日（日別=当日 / 週別=月曜日 / 月別=月初日）へ丸める
    def bucket_key(date)
      case @granularity
      when "day"
        date
      when "week"
        date - ((date.wday - 1) % 7) # wday: 日=0, 月=1..土=6 → その週の月曜日へ揃える
      when "month"
        Date.new(date.year, date.month, 1)
      end
    end

    # 開始日〜終了日の全バケットを隙間なく生成（欠損日 0 埋めの土台）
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

    # 棒グラフのデータセット配列を構築（単一合計 or カテゴリ別積み上げ）
    def build_datasets(buckets, total_series, by_category)
      if @stacked && by_category.any?
        by_category.keys.sort.each_with_index.map do |cat, idx|
          color = PALETTE[idx % PALETTE.size]
          {
            type: "bar",
            label: cat,
            data: buckets.map { |b| by_category[cat][b[:key]].round(2) },
            backgroundColor: "#{color}cc", # 末尾 cc はアルファ値（約 80% 不透明）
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
            backgroundColor: "#c02832cc",
            borderColor: "#9e1b24",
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

    # 単純移動平均（直近 window 期間の平均値を各点ごとに算出）
    def compute_moving_average(values, window)
      values.each_index.map do |i|
        start_idx = [0, i - window + 1].max
        slice = values[start_idx..i]
        (slice.sum / slice.size.to_f).round(2)
      end
    end

    # 前年同期のデータを取得し、日付を +1 年（週別は +52 週=364 日）シフトして同一軸へ重ねる
    def build_prev_year_dataset(buckets, from_date, to_date)
      prev_from, prev_to = if @granularity == "week"
                             [from_date - 364, to_date - 364]
                           else
                             [from_date << 12, to_date << 12]
                           end

      prev_rows = @base_relation.in_period(prev_from, prev_to).pluck(:recorded_on, :amount)
      shifted_totals = Hash.new(0.0)

      prev_rows.each do |recorded_on, amount|
        # Date#>> 12 は「12 ヶ月後」を返す
        aligned_date = @granularity == "week" ? recorded_on + 364 : (recorded_on >> 12)
        shifted_totals[bucket_key(aligned_date)] += amount.to_f
      end

      {
        type: "line",
        label: "前年同期",
        data: buckets.map { |b| shifted_totals[b[:key]].round(2) },
        borderColor: "#64748b",
        backgroundColor: "#64748b",
        borderWidth: 2,
        borderDash: [2, 3],
        pointRadius: 1,
        tension: 0.2,
        order: 1
      }
    end

    # サマリーカード用の集計値と、直前同日数の前期比（%）を算出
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
