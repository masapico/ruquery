# frozen_string_literal: true

# ==============================================================================
# services/search_index.rb
# ------------------------------------------------------------------------------
# SQLite FTS5（trigram トークナイザ）を使った横断検索サービス。
# Document（資料・メモ）・MiruSnapshot（グラフ・吹き出しコメント）・Metric（定期データ）
# を単一の仮想テーブル `search_entries` へ同期し、一括検索します。
#
# - 3 文字以上の検索語: FTS5 MATCH + bm25 ランキングで高速検索
# - 1〜2 文字の検索語（例: 「売上」「東京」）: trigram 非対象のため LIKE へ自動フォールバック
# ==============================================================================

module Services
  class SearchIndex
    ITEM_TYPES = %w[Document MiruSnapshot Metric Topic Task LogEntry].freeze

    class << self
      def upsert!(record)
        attrs = extract_attributes(record)
        return unless attrs

        conn = ActiveRecord::Base.connection
        remove!(attrs[:item_type], attrs[:item_id])
        sql = ActiveRecord::Base.sanitize_sql_array([
          <<~SQL,
            INSERT INTO search_entries (item_type, item_id, title, subtitle, body, tags, reference_date)
            VALUES (?, ?, ?, ?, ?, ?, ?)
          SQL
          attrs[:item_type],
          attrs[:item_id],
          attrs[:title],
          attrs[:subtitle],
          attrs[:body],
          attrs[:tags],
          attrs[:reference_date]
        ])
        conn.execute(sql)
      end

      def remove!(item_type, item_id)
        conn = ActiveRecord::Base.connection
        sql = ActiveRecord::Base.sanitize_sql_array([
          "DELETE FROM search_entries WHERE item_type = ? AND item_id = ?",
          item_type.to_s,
          item_id.to_i
        ])
        conn.execute(sql)
      end

      # MetricImporter は insert_all! を使うため、バッチ単位でインデックスへ同期する
      def index_metrics_for_batch!(batch)
        ActiveRecord::Base.transaction do
          batch.metrics.find_each { |m| upsert!(m) }
        end
      end

      # LogImporter は insert_all! を使うため、バッチ単位で FTS5 インデックスへ一括同期する
      def index_logs_for_batch!(batch)
        ActiveRecord::Base.transaction do
          batch.log_entries.find_each { |entry| upsert!(entry) }
        end
      end

      # ログバッチ削除時に紐づく FTS5 エントリを単一 SQL で一括削除する
      def remove_logs_for_batch!(batch_id)
        conn = ActiveRecord::Base.connection
        sql = ActiveRecord::Base.sanitize_sql_array([
          "DELETE FROM search_entries WHERE item_type = 'LogEntry' AND item_id IN (SELECT id FROM log_entries WHERE import_batch_id = ?)",
          batch_id.to_i
        ])
        conn.execute(sql)
      end

      # 全モデルのレコードから FTS5 インデックスを再構築する（rake search:rebuild 用）
      def rebuild!
        count = 0
        ActiveRecord::Base.transaction do
          ActiveRecord::Base.connection.execute("DELETE FROM search_entries")
          Document.find_each { |d| upsert!(d); count += 1 }
          MiruSnapshot.find_each { |s| upsert!(s); count += 1 }
          Metric.find_each { |m| upsert!(m); count += 1 }
          Topic.find_each { |t| upsert!(t); count += 1 }
          Task.find_each { |tk| upsert!(tk); count += 1 }
          LogEntry.find_each { |le| upsert!(le); count += 1 }
        end
        count
      end

      # 横断検索を実行し、結果配列と種別ごとのヒット件数を返す
      def search(query, types: nil, limit: 60, offset: 0)
        terms = tokenize_query(query)
        return { results: [], counts: {}, terms: [] } if terms.empty?

        selected_types = normalize_types(types)
        use_fts = terms.all? { |t| t.length >= 3 }

        rows = if use_fts
                 search_with_fts5(terms, selected_types, limit, offset)
               else
                 search_with_like(terms, selected_types, limit, offset)
               end
        counts = count_by_type(terms, use_fts)

        results = rows.map do |row|
          {
            item_type: row["item_type"],
            item_id: row["item_id"].to_i,
            title: row["title"].to_s,
            subtitle: row["subtitle"].to_s,
            excerpt: build_excerpt(row["body"].to_s, terms),
            tags: row["tags"].to_s,
            reference_date: row["reference_date"].to_s,
            url: item_url(row["item_type"], row["item_id"].to_i, row["title"].to_s, query)
          }
        end

        { results: results, counts: counts, terms: terms }
      end

      def tokenize_query(query)
        query.to_s.strip.split(/[\s　]+/).map(&:strip).reject(&:empty?).uniq
      end

      private

      def extract_attributes(record)
        case record
        when Document
          {
            item_type: "Document",
            item_id: record.id,
            title: record.title.to_s,
            subtitle: [record.doc_type.upcase, record.file_path.presence].compact.join(" / "),
            body: record.searchable_body_text,
            tags: record.tags.to_s,
            reference_date: record.reference_date&.iso8601.to_s
          }
        when MiruSnapshot
          {
            item_type: "MiruSnapshot",
            item_id: record.id,
            title: record.title.to_s,
            subtitle: [record.chart_type.presence, record.source_dataset.presence].compact.join(" / "),
            body: [record.description, record.comments_text].reject(&:blank?).join("\n"),
            tags: record.tags.to_s,
            reference_date: record.snapshot_date&.iso8601.to_s
          }
        when Metric
          meta_text = record.metadata.is_a?(Hash) ? record.metadata.map { |k, v| "#{k}: #{v}" }.join(" ") : ""
          {
            item_type: "Metric",
            item_id: record.id,
            title: record.title.presence || record.category.presence || record.dataset_name.to_s,
            subtitle: [record.dataset_name, record.category.presence, record.sub_category.presence].compact.join(" / "),
            body: ["金額・数値: #{record.amount.to_f}", meta_text].reject(&:empty?).join(" / "),
            tags: [record.dataset_name, record.category].reject(&:blank?).join(", "),
            reference_date: record.recorded_on&.iso8601.to_s
          }
        when Topic
          {
            item_type: "Topic",
            item_id: record.id,
            title: record.title.to_s,
            subtitle: record.archived? ? "アーカイブ" : "進行中プロジェクト",
            body: record.summary.to_s,
            tags: record.status.to_s,
            reference_date: record.updated_at&.to_date&.iso8601.to_s
          }
        when Task
          {
            item_type: "Task",
            item_id: record.id,
            title: record.title.to_s,
            subtitle: [record.status_label, record.context.presence, record.topic&.title].compact.join(" / "),
            body: record.note.to_s,
            tags: [record.status, record.context.presence].compact.join(", "),
            reference_date: (record.due_on || record.updated_at&.to_date)&.iso8601.to_s
          }
        when LogEntry
          ctx_text = record.context.is_a?(Hash) ? record.context.map { |k, v| "#{k}: #{v}" }.join(" ") : ""
          first = record.first_line
          short_msg = first.length > 80 ? "#{first.slice(0, 80)}…" : first
          {
            item_type: "LogEntry",
            item_id: record.id,
            title: "[#{record.level}] #{record.component.presence || 'log'} — #{short_msg}",
            subtitle: [record.occurred_at&.strftime("%Y-%m-%d %H:%M:%S"), record.component.presence].compact.join(" / "),
            body: [record.message, ctx_text].reject(&:blank?).join("\n"),
            tags: [record.level, record.component.presence].compact.join(", "),
            reference_date: record.occurred_at&.to_date&.iso8601.to_s
          }
        end
      end

      def normalize_types(types)
        list = Array(types).map(&:to_s).select { |t| ITEM_TYPES.include?(t) }
        list.empty? ? ITEM_TYPES : list
      end

      def fts5_match_expr(terms)
        terms.map { |t| %("#{t.gsub('"', '""')}") }.join(" ")
      end

      def search_with_fts5(terms, selected_types, limit, offset = 0)
        placeholders = selected_types.map { "?" }.join(", ")
        sql = ActiveRecord::Base.sanitize_sql_array([
          <<~SQL,
            SELECT item_type, item_id, title, subtitle, body, tags, reference_date
            FROM search_entries
            WHERE search_entries MATCH ?
              AND item_type IN (#{placeholders})
            ORDER BY bm25(search_entries, 5.0, 2.0, 1.0, 3.0), reference_date DESC
            LIMIT ?
            OFFSET ?
          SQL
          fts5_match_expr(terms),
          *selected_types,
          limit.to_i,
          [offset.to_i, 0].max
        ])
        ActiveRecord::Base.connection.select_all(sql).to_a
      end

      def search_with_like(terms, selected_types, limit, offset = 0)
        placeholders = selected_types.map { "?" }.join(", ")
        like_clauses = terms.map { "(title || ' ' || subtitle || ' ' || body || ' ' || tags) LIKE ?" }
        like_params = terms.map { |t| "%#{ActiveRecord::Base.sanitize_sql_like(t)}%" }

        sql = ActiveRecord::Base.sanitize_sql_array([
          <<~SQL,
            SELECT item_type, item_id, title, subtitle, body, tags, reference_date
            FROM search_entries
            WHERE #{like_clauses.join(' AND ')}
              AND item_type IN (#{placeholders})
            ORDER BY reference_date DESC, item_id DESC
            LIMIT ?
            OFFSET ?
          SQL
          *like_params,
          *selected_types,
          limit.to_i,
          [offset.to_i, 0].max
        ])
        ActiveRecord::Base.connection.select_all(sql).to_a
      end

      def count_by_type(terms, use_fts)
        rows = if use_fts
                 sql = ActiveRecord::Base.sanitize_sql_array([
                   "SELECT item_type, COUNT(*) AS cnt FROM search_entries WHERE search_entries MATCH ? GROUP BY item_type",
                   fts5_match_expr(terms)
                 ])
                 ActiveRecord::Base.connection.select_all(sql).to_a
               else
                 like_clauses = terms.map { "(title || ' ' || subtitle || ' ' || body || ' ' || tags) LIKE ?" }
                 like_params = terms.map { |t| "%#{ActiveRecord::Base.sanitize_sql_like(t)}%" }
                 sql = ActiveRecord::Base.sanitize_sql_array([
                   "SELECT item_type, COUNT(*) AS cnt FROM search_entries WHERE #{like_clauses.join(' AND ')} GROUP BY item_type",
                   *like_params
                 ])
                 ActiveRecord::Base.connection.select_all(sql).to_a
               end

        rows.each_with_object({}) { |r, h| h[r["item_type"]] = r["cnt"].to_i }
      end

      # 本文から検索語周辺の抜粋（最大 180 文字程度）を切り出す
      def build_excerpt(text, terms)
        clean = text.to_s.gsub(/\s+/, " ").strip
        return "" if clean.empty?

        first_pos = terms.map { |t| clean.downcase.index(t.downcase) }.compact.min
        return clean.slice(0, 180) + (clean.length > 180 ? "…" : "") if first_pos.nil?

        start_idx = [first_pos - 50, 0].max
        slice = clean.slice(start_idx, 180)
        prefix = start_idx.positive? ? "…" : ""
        suffix = (start_idx + 180) < clean.length ? "…" : ""
        "#{prefix}#{slice}#{suffix}"
      end

      def item_url(item_type, item_id, title, query = nil)
        case item_type
        when "Document"
          qs = query.to_s.strip.empty? ? "" : "?q=#{URI.encode_www_form_component(query.to_s.strip)}"
          "/documents/#{item_id}#{qs}"
        when "MiruSnapshot"
          "/miru/?snapshot_id=#{item_id}"
        when "Metric"
          "/records?q=#{URI.encode_www_form_component(title)}"
        when "Topic"
          "/topics/#{item_id}"
        when "Task"
          "/tasks?highlight=#{item_id}"
        when "LogEntry"
          "/logs?highlight=#{item_id}"
        else
          "/"
        end
      end
    end
  end
end
