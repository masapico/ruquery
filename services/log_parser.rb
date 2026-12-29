# frozen_string_literal: true

# ==============================================================================
# services/log_parser.rb
# ------------------------------------------------------------------------------
# プレビュー（POST /api/logs/preview）と本取り込み（Importers::LogImporter）の
# 両方で共有する Pure Ruby ログパーサー。
#
# 対応モード（parser_type）:
#   - "auto"       : 行ごとに JSONL / アクセスログ / 標準テキスト / 複数行スタックトレースを自動判定
#   - "standard"   : 一般的な日時＋レベル＋コンポーネント＋メッセージ（key=value 抽出付き）
#   - "jsonl"      : JSON Lines（残余キーはすべて context へ）
#   - "access_log" : Apache / Nginx Common・Combined アクセスログ
#   - "csv_tsv"    : CSV / TSV ログ（Windows イベントログ等。列マッピング対応）
#   - "regex"      : ユーザー定義正規表現（名前付きキャプチャ ?<time>, ?<level>, ?<component>, ?<message>）
# ==============================================================================

require "csv"
require "json"
require "time"

module Services
  class LogParser
    PARSER_TYPES = %w[auto standard jsonl access_log csv_tsv regex field_regex].freeze

    LEVEL_MAP = {
      "FATAL" => "FATAL", "CRIT" => "FATAL", "CRITICAL" => "FATAL",
      "ALERT" => "FATAL", "EMERG" => "FATAL", "EMERGENCY" => "FATAL",
      "重大" => "FATAL", "致命的" => "FATAL",
      "ERROR" => "ERROR", "ERR" => "ERROR", "SEVERE" => "ERROR",
      "エラー" => "ERROR", "障害" => "ERROR",
      "WARN" => "WARN", "WARNING" => "WARN", "警告" => "WARN", "注意" => "WARN",
      "INFO" => "INFO", "INFORMATION" => "INFO", "NOTICE" => "INFO", "情報" => "INFO",
      "DEBUG" => "DEBUG", "TRACE" => "DEBUG", "FINE" => "DEBUG", "FINEST" => "DEBUG",
      "デバッグ" => "DEBUG"
    }.freeze

    # Apache / Nginx Common & Combined Access Log
    ACCESS_LOG_REGEX = /\A(?<ip>\S+)\s+\S+\s+(?<user>\S+)\s+\[(?<time>[^\]]+)\]\s+"(?<method>[A-Z]+)\s+(?<path>\S+)(?:\s+HTTP\/[\d.]+)?"\s+(?<status>\d{3})\s+(?<bytes>\d+|-)(?:\s+"(?<referer>[^"]*)"\s+"(?<ua>[^"]*)")?/.freeze

    # 標準アプリケーションログ（日時 + レベル + 任意コンポーネント + メッセージ）
    STANDARD_LOG_REGEX = /\A\[?(?<time>\d{4}[-\/]\d{2}[-\/]\d{2}[T ]\d{2}:\d{2}:\d{2}(?:[.,]\d{1,6})?(?:Z|[+-]\d{2}:?\d{2})?)\]?\s+\[?(?<level>FATAL|CRITICAL|CRIT|ERROR|ERR|SEVERE|WARNING|WARN|INFO|NOTICE|DEBUG|TRACE)\]?\s*(?:\[(?<comp_b>[^\]]+)\]|(?<comp_c>[A-Za-z0-9_.\-\/]+)(?:\s*[:\-]\s+))?\s*(?<message>.*)\z/i.freeze

    # 複数行スタックトレースや継続行とみなす判定
    CONTINUATION_REGEX = /\A(?:\s+|Traceback\b|Caused by:|from\s+\S+:\d+|at\s+\S+\(|File\s+"[^"]+",\s+line\s+\d+)/.freeze

    # CSV/TSV 自動推定用の列名エイリアス
    CSV_ALIASES = {
      time: %w[occurred_at timestamp time datetime date 日時 発生日時 日付と時刻 タイムスタンプ],
      level: %w[level severity lvl log_level レベル 重要度 種別],
      component: %w[component source logger service module app ソース コンポーネント モジュール 出力元],
      message: %w[message msg detail description text メッセージ 内容 詳細 説明]
    }.freeze

    # 画面でそのまま使える正規表現テンプレート集
    REGEX_TEMPLATES = [
      {
        label: "標準日時 [LEVEL] component: message",
        pattern: '^(?<time>\d{4}[-\/]\d{2}[-\/]\d{2}[T ]\d{2}:\d{2}:\d{2}(?:\.\d+)?)\s+\[(?<level>\w+)\]\s+(?<component>[^:\s]+):\s*(?<message>.*)$'
      },
      {
        label: "日時 LEVEL (component) - message",
        pattern: '^(?<time>\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})\s+(?<level>\w+)\s+\((?<component>[^)]+)\)\s+-\s+(?<message>.*)$'
      },
      {
        label: "Syslog 形式 (Mon DD HH:MM:SS host proc: msg)",
        pattern: '^(?<time>[A-Z][a-z]{2}\s+\d{1,2}\s+\d{2}:\d{2}:\d{2})\s+(?<host>\S+)\s+(?<component>[^:\[\s]+)(?:\[(?<pid>\d+)\])?:\s*(?<message>.*)$'
      }
    ].freeze

    attr_reader :parser_type, :pattern, :options, :default_component, :fallback_time

    def initialize(parser_type: "auto", pattern: "", options: {}, default_component: "", fallback_time: nil)
      @parser_type = PARSER_TYPES.include?(parser_type.to_s) ? parser_type.to_s : "auto"
      @pattern = pattern.to_s
      @options = (options.is_a?(Hash) ? options : {}).transform_keys(&:to_s)
      @default_component = default_component.to_s.strip
      @fallback_time = fallback_time || Time.current
    end

    # テキスト全体をパースし、{ entries:, stats:, error: } を返す
    def parse_text(text, max_entries: nil)
      clean = text.to_s.sub(/\A\xEF\xBB\xBF/, "").gsub("\r\n", "\n").gsub("\r", "\n")

      if parser_type == "csv_tsv"
        return parse_csv_tsv(clean, max_entries: max_entries)
      end

      compiled_regex = nil
      field_regexes = nil
      if parser_type == "regex"
        if pattern.strip.empty?
          return empty_result(error: "正規表現パターンを入力してください")
        end

        begin
          compiled_regex = Regexp.new(pattern)
        rescue RegexpError => e
          return empty_result(error: "正規表現の構文エラー: #{e.message}")
        end
      elsif parser_type == "field_regex"
        field_regexes, err = compile_field_regexes
        return empty_result(error: err) if err
      end

      multiline = @options.fetch("multiline", true)
      multiline = !(multiline == false || multiline.to_s == "0" || multiline.to_s == "false")

      entries = []
      total_lines = 0
      matched_count = 0
      fallback_count = 0

      clean.each_line do |raw_line|
        line = raw_line.chomp
        next if line.strip.empty?

        total_lines += 1
        parsed = parse_single_line(line, compiled_regex: compiled_regex, field_regexes: field_regexes)

        if parsed
          break if max_entries && entries.size >= max_entries

          entries << parsed
          matched_count += 1
        elsif multiline && entries.any? && (%w[regex field_regex].include?(parser_type) || CONTINUATION_REGEX.match?(line))
          # 継続行（スタックトレース等）は直前のエントリへ結合
          entries.last[:message] = "#{entries.last[:message]}\n#{line}"
        else
          break if max_entries && entries.size >= max_entries

          entries << {
            occurred_at: fallback_time,
            level: "UNKNOWN",
            component: default_component,
            message: line,
            context: nil,
            matched_rule: "fallback"
          }
          fallback_count += 1
        end
      end

      {
        entries: entries,
        stats: {
          total_lines: total_lines,
          parsed_entries: entries.size,
          matched_count: matched_count,
          fallback_count: fallback_count,
          headers: []
        },
        error: nil
      }
    end

    def self.normalize_level(raw)
      str = raw.to_s.strip
      return "UNKNOWN" if str.empty?

      LEVEL_MAP[str.upcase] || LEVEL_MAP[str] || "UNKNOWN"
    end

    private

    def empty_result(error: nil)
      {
        entries: [],
        stats: { total_lines: 0, parsed_entries: 0, matched_count: 0, fallback_count: 0, headers: [] },
        error: error
      }
    end

    def parse_single_line(line, compiled_regex: nil, field_regexes: nil)
      case parser_type
      when "jsonl"
        parse_jsonl_line(line)
      when "access_log"
        parse_access_log_line(line)
      when "standard"
        parse_standard_line(line)
      when "regex"
        parse_regex_line(line, compiled_regex)
      when "field_regex"
        parse_field_regex_line(line, field_regexes)
      else # "auto"
        parse_jsonl_line(line) || parse_access_log_line(line) || parse_standard_line(line)
      end
    end

    def compile_field_regexes
      labels = {
        "time_regex" => "日時パターン",
        "level_regex" => "レベルパターン",
        "component_regex" => "出力元パターン",
        "message_regex" => "メッセージパターン"
      }
      compiled = {}
      labels.each do |key, label|
        raw = @options[key].to_s.strip
        next if raw.empty?

        begin
          compiled[key] = Regexp.new(raw)
        rescue RegexpError => e
          return [nil, "#{label}の正規表現エラー: #{e.message}"]
        end
      end

      return [nil, "日時・レベル・出力元・メッセージのいずれかの正規表現を入力してください"] if compiled.empty?

      [compiled, nil]
    end

    def parse_field_regex_line(line, field_regexes)
      matches = {}
      field_regexes.each do |key, re|
        m = re.match(line)
        matches[key] = m if m
      end

      # 日時パターンが指定されている場合、それにマッチしない行は継続行/未マッチ扱いとする
      if field_regexes.key?("time_regex")
        return nil unless matches["time_regex"]
      else
        return nil if matches.empty?
      end

      extract = ->(m) { m ? (m.captures.compact.first || m[0]).to_s.strip : nil }

      raw_time = extract.call(matches["time_regex"])
      raw_level = extract.call(matches["level_regex"])
      raw_comp = extract.call(matches["component_regex"])

      msg = if field_regexes.key?("message_regex")
              extract.call(matches["message_regex"]).to_s
            else
              # メッセージ欄が空の場合は、他項目のマッチ部分を除いた残りテキストを自動抽出
              rem = line.dup
              %w[time_regex level_regex component_regex].each do |k|
                next unless matches[k]

                rem = rem.sub(matches[k][0], " ")
              end
              rem.gsub(/\s+/, " ").sub(/\A[\s:\-|]+\s*/, "").strip
            end
      msg = line if msg.empty?

      ctx = extract_kv_pairs(msg)

      {
        occurred_at: parse_timestamp(raw_time) || fallback_time,
        level: raw_level ? self.class.normalize_level(raw_level) : "INFO",
        component: raw_comp.to_s.strip.presence || default_component,
        message: msg,
        context: ctx.empty? ? nil : ctx,
        matched_rule: "field_regex"
      }
    end

    def parse_jsonl_line(line)
      stripped = line.strip
      return nil unless stripped.start_with?("{") && stripped.end_with?("}")

      obj = JSON.parse(stripped)
      return nil unless obj.is_a?(Hash)

      raw_time = pick_key(obj, %w[occurred_at timestamp time @timestamp ts datetime])
      raw_level = pick_key(obj, %w[level severity lvl log_level])
      raw_comp = pick_key(obj, %w[component logger service module source app])
      raw_msg = pick_key(obj, %w[message msg error text])

      used = %w[occurred_at timestamp time @timestamp ts datetime level severity lvl log_level component logger service module source app message msg error text]
      extra = obj.reject { |k, _| used.include?(k.to_s.downcase) }

      {
        occurred_at: parse_timestamp(raw_time) || fallback_time,
        level: raw_level ? self.class.normalize_level(raw_level) : "INFO",
        component: raw_comp.to_s.strip.presence || default_component,
        message: raw_msg.nil? ? stripped : raw_msg.to_s,
        context: extra.empty? ? nil : extra,
        matched_rule: "jsonl"
      }
    rescue JSON::ParserError
      nil
    end

    def parse_access_log_line(line)
      m = ACCESS_LOG_REGEX.match(line)
      return nil unless m

      status = m[:status].to_i
      level = if status >= 500
                "ERROR"
              elsif status >= 400
                "WARN"
              else
                "INFO"
              end

      ctx = {
        "ip" => m[:ip],
        "method" => m[:method],
        "path" => m[:path],
        "status" => status,
        "bytes" => m[:bytes] == "-" ? 0 : m[:bytes].to_i
      }
      ctx["referer"] = m[:referer] if m[:referer].present? && m[:referer] != "-"
      ctx["ua"] = m[:ua] if m[:ua].present? && m[:ua] != "-"

      {
        occurred_at: parse_timestamp(m[:time]) || fallback_time,
        level: level,
        component: default_component.presence || "http",
        message: "#{m[:method]} #{m[:path]} -> #{status} (#{m[:bytes]} bytes)",
        context: ctx,
        matched_rule: "access_log"
      }
    end

    def parse_standard_line(line)
      m = STANDARD_LOG_REGEX.match(line)
      return nil unless m

      msg = m[:message].to_s.strip
      comp = (m[:comp_b] || m[:comp_c]).to_s.strip
      comp = default_component if comp.empty?

      ctx = extract_kv_pairs(msg)

      {
        occurred_at: parse_timestamp(m[:time]) || fallback_time,
        level: self.class.normalize_level(m[:level]),
        component: comp,
        message: msg,
        context: ctx.empty? ? nil : ctx,
        matched_rule: "standard"
      }
    end

    def parse_regex_line(line, compiled_regex)
      m = compiled_regex.match(line)
      return nil unless m

      names = m.names
      raw_time = names.include?("time") ? m["time"] : nil
      raw_level = names.include?("level") ? m["level"] : nil
      raw_comp = names.include?("component") ? m["component"] : nil
      raw_msg = names.include?("message") ? m["message"] : line

      standard_names = %w[time level component message]
      extra = {}
      names.each do |n|
        next if standard_names.include?(n)

        extra[n] = m[n] unless m[n].nil?
      end

      {
        occurred_at: parse_timestamp(raw_time) || fallback_time,
        level: raw_level ? self.class.normalize_level(raw_level) : "INFO",
        component: raw_comp.to_s.strip.presence || default_component,
        message: raw_msg.to_s.strip,
        context: extra.empty? ? nil : extra,
        matched_rule: "regex"
      }
    end

    def parse_csv_tsv(clean, max_entries: nil)
      first_line = clean.lines.first.to_s
      col_sep = case @options["delimiter"].to_s
                when "tab", "\t" then "\t"
                when "comma", "," then ","
                else first_line.count("\t") > first_line.count(",") ? "\t" : ","
                end

      table = CSV.parse(clean, headers: true, col_sep: col_sep, skip_blanks: true, liberal_parsing: true)
      headers = table.headers.compact.map { |h| h.to_s.strip }
      return empty_result(error: "CSV / TSV のヘッダ行を検出できませんでした") if headers.empty?

      time_col = resolve_csv_col(headers, @options["time_col"], CSV_ALIASES[:time])
      level_col = resolve_csv_col(headers, @options["level_col"], CSV_ALIASES[:level])
      comp_col = resolve_csv_col(headers, @options["component_col"], CSV_ALIASES[:component])
      msg_col = resolve_csv_col(headers, @options["message_col"], CSV_ALIASES[:message])

      used_cols = [time_col, level_col, comp_col, msg_col].compact
      entries = []
      matched_count = 0
      fallback_count = 0

      table.each do |row|
        break if max_entries && entries.size >= max_entries

        cleaned = {}
        row.each do |k, v|
          next if k.nil?

          cleaned[k.to_s.strip] = v.to_s.strip
        end
        next if cleaned.values.all?(&:empty?)

        parsed_time = time_col ? parse_timestamp(cleaned[time_col]) : nil
        level = level_col ? self.class.normalize_level(cleaned[level_col]) : "INFO"
        comp = comp_col ? cleaned[comp_col].presence : nil
        msg = msg_col ? cleaned[msg_col].to_s : cleaned.values.reject(&:empty?).join(" | ")
        extra = cleaned.reject { |k, v| used_cols.include?(k) || v.empty? }

        if parsed_time
          matched_count += 1
        else
          fallback_count += 1
        end

        entries << {
          occurred_at: parsed_time || fallback_time,
          level: level,
          component: comp || default_component,
          message: msg,
          context: extra.empty? ? nil : extra,
          matched_rule: "csv_tsv"
        }
      end

      {
        entries: entries,
        stats: {
          total_lines: table.size,
          parsed_entries: entries.size,
          matched_count: matched_count,
          fallback_count: fallback_count,
          headers: headers,
          detected_columns: {
            time_col: time_col,
            level_col: level_col,
            component_col: comp_col,
            message_col: msg_col,
            delimiter: col_sep == "\t" ? "tab" : "comma"
          }
        },
        error: nil
      }
    rescue CSV::MalformedCSVError => e
      empty_result(error: "CSV / TSV の解析エラー: #{e.message}")
    end

    def resolve_csv_col(headers, explicit, aliases)
      return explicit if explicit.present? && headers.include?(explicit)

      headers.find { |h| aliases.include?(h.downcase) || aliases.include?(h) }
    end

    def pick_key(hash, candidates)
      candidates.each do |c|
        key = hash.keys.find { |k| k.to_s.downcase == c }
        return hash[key] if key && !hash[key].nil?
      end
      nil
    end

    # メッセージ中の key=value / key="quoted value" を軽量抽出
    def extract_kv_pairs(text)
      ctx = {}
      text.scan(/(?:^|\s)([A-Za-z_][A-Za-z0-9_.-]{0,30})=(?:"([^"]*)"|([^\s,;)]+))/) do |k, quoted, bare|
        val = quoted || bare
        ctx[k] = val unless val.nil? || val.empty?
      end
      ctx
    end

    def parse_timestamp(val)
      return nil if val.nil?
      return val.getlocal if val.is_a?(Time)

      if val.is_a?(Numeric)
        ts = val > 10_000_000_000 ? val / 1000.0 : val.to_f
        return Time.at(ts).getlocal
      end

      str = val.to_s.strip
      return nil if str.empty?

      # Apache/Nginx 形式: 29/Dec/2026:10:15:23 +0900
      if (m = /\A(\d{2})\/([A-Za-z]{3})\/(\d{4}):(\d{2}:\d{2}:\d{2})(?:\s*([+-]\d{4}))?\z/.match(str))
        return Time.parse("#{m[1]} #{m[2]} #{m[3]} #{m[4]} #{m[5]}".strip).getlocal
      end

      # カンマ区切りミリ秒 (2026-12-29 10:15:23,456) やスラッシュ日付 (2026/12/29) を正規化
      normalized = str.sub(/\A(\d{4})\/(\d{2})\/(\d{2})/, '\1-\2-\3').sub(/,(\d{1,6})/, '.\1')
      Time.parse(normalized).getlocal
    rescue ArgumentError
      nil
    end
  end
end
