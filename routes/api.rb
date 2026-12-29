# frozen_string_literal: true

# ==============================================================================
# routes/api.rb
# ------------------------------------------------------------------------------
# ダッシュボード・ログビューアおよび `/miru/` 連携ブリッジ向けの軽量 JSON API。
# ==============================================================================

class RuQueryApp < Sinatra::Base
  # `/miru/` 連携バー用のデータセット・カテゴリ一覧（後方互換）
  get "/api/datasets" do
    content_type :json
    {
      datasets: Metric.datasets,
      categories: Metric.categories(params[:dataset].presence)
    }.to_json
  end

  # `/miru/` の統合セレクタおよび初期パネル向けに取り込み済みデータ一覧を返す
  get "/api/miru/sources" do
    content_type :json

    datasets = Metric.group(:dataset_name)
                     .order(:dataset_name)
                     .pluck(:dataset_name, Arel.sql("COUNT(*)"), Arel.sql("MIN(recorded_on)"), Arel.sql("MAX(recorded_on)"))
                     .map do |name, count, min_d, max_d|
      {
        name: name,
        count: count.to_i,
        from: min_d.respond_to?(:iso8601) ? min_d.iso8601 : min_d&.to_s,
        to: max_d.respond_to?(:iso8601) ? max_d.iso8601 : max_d&.to_s
      }
    end

    metric_batch_records = ImportBatch.where(source_type: "metric_csv_xlsx").succeeded.recent.limit(30).to_a
    metric_batch_datasets = if metric_batch_records.any?
                              Metric.where(import_batch_id: metric_batch_records.map(&:id))
                                    .group(:import_batch_id)
                                    .pluck(:import_batch_id, Arel.sql("MIN(dataset_name)"))
                                    .to_h
                            else
                              {}
                            end
    metric_batches = metric_batch_records.map do |b|
      {
        id: b.id,
        file_name: b.file_name,
        dataset_name: metric_batch_datasets[b.id].to_s,
        record_count: b.record_count.to_i,
        imported_at: b.imported_at&.iso8601
      }
    end

    log_batches = ImportBatch.where(source_type: "app_log").succeeded.recent.limit(30).map do |b|
      {
        id: b.id,
        file_name: b.file_name,
        record_count: b.record_count.to_i,
        imported_at: b.imported_at&.iso8601
      }
    end

    documents = Document.where(doc_type: Document::MIRU_LOADABLE_TYPES)
                        .where.not(stored_file_path: "")
                        .recent
                        .limit(60)
                        .select(&:stored_file?)
                        .first(30)
                        .map do |d|
      {
        id: d.id,
        title: d.title,
        doc_type: d.doc_type,
        file_name: d.miru_filename,
        reference_date: d.reference_date&.iso8601
      }
    end

    {
      datasets: datasets,
      metric_batches: metric_batches,
      log_batches: log_batches,
      total_log_count: LogEntry.count,
      documents: documents
    }.to_json
  end

  # `/miru/` へそのまま流し込めるフラット JSON 配列を返す
  get "/api/records.json" do
    content_type :json
    filters = {
      q: params[:q].to_s.strip.presence,
      dataset: params[:dataset].to_s.strip.presence,
      category: params[:category].to_s.strip.presence,
      batch_id: params[:batch_id].to_i.positive? ? params[:batch_id].to_i : nil,
      from: params[:from].to_s.strip.presence,
      to: params[:to].to_s.strip.presence
    }.compact

    relation = Metric.filter(filters).chronological
    Services::MetricExporter.new(relation).to_miru_json
  end

  # --- Phase 4: ログ解析・プレビュー・Miru 連携 API ---

  # ログ取り込み前の先頭プレビュー（Services::LogParser を本取り込みと完全共有）
  post "/api/logs/preview" do
    content_type :json
    payload = parse_json_body

    sample_text = payload["sample_text"].to_s
    if sample_text.strip.empty?
      return { entries: [], stats: { total_lines: 0, parsed_entries: 0, matched_count: 0, fallback_count: 0, headers: [] }, error: nil }.to_json
    end

    parser_type = payload["parser_type"].to_s.strip.presence || "auto"
    pattern = payload["pattern"].to_s
    options = payload["options"].is_a?(Hash) ? payload["options"] : {}
    default_component = payload["dataset_name"].to_s.strip

    parser = Services::LogParser.new(
      parser_type: parser_type,
      pattern: pattern,
      options: options,
      default_component: default_component
    )
    res = parser.parse_text(sample_text, max_entries: 30)

    formatted_entries = res[:entries].map do |e|
      {
        occurred_at: e[:occurred_at]&.strftime("%Y-%m-%d %H:%M:%S"),
        level: e[:level],
        component: e[:component],
        message: e[:message],
        context: e[:context],
        matched_rule: e[:matched_rule]
      }
    end

    {
      entries: formatted_entries,
      stats: res[:stats],
      error: res[:error]
    }.to_json
  end

  # 時間帯別・レベル別のログ件数集計（/logs の Chart.js 積み上げ棒グラフ用）
  get "/api/logs/timeseries" do
    content_type :json
    filters = {
      q: params[:q].to_s.strip.presence,
      level: params[:level].to_s.strip.presence,
      component: params[:component].to_s.strip.presence,
      batch_id: params[:batch_id].to_i.positive? ? params[:batch_id].to_i : nil,
      from: params[:from].to_s.strip.presence,
      to: params[:to].to_s.strip.presence
    }.compact

    relation = LogEntry.filter(filters)
    Services::LogAggregator.new(relation, granularity: params[:granularity].presence || "hour").call.to_json
  end

  # `/miru/?source=logs` へそのまま流し込めるログのフラット JSON 配列
  get "/api/logs.json" do
    content_type :json
    filters = {
      q: params[:q].to_s.strip.presence,
      level: params[:level].to_s.strip.presence,
      component: params[:component].to_s.strip.presence,
      batch_id: params[:batch_id].to_i.positive? ? params[:batch_id].to_i : nil,
      from: params[:from].to_s.strip.presence,
      to: params[:to].to_s.strip.presence
    }.compact

    limit = [[params.fetch("limit", "5000").to_i, 1].max, 20_000].min
    relation = LogEntry.filter(filters).chronological
    Services::LogExporter.new(relation).to_miru_json(limit: limit)
  end

  # 保存済みスナップショット一覧（メタデータ）
  get "/api/snapshots" do
    content_type :json
    MiruSnapshot.recent.limit(100).map { |s| snapshot_summary_hash(s) }.to_json
  end

  # 保存済みスナップショット検索（プロジェクト紐づけピッカー等で使用）
  # ※ /api/snapshots/:id より先に定義して "search" が :id に吸われないようにする
  get "/api/snapshots/search" do
    content_type :json
    snaps = MiruSnapshot.recent.search(params[:q].to_s.strip.presence)
    if params[:exclude_topic_id].to_i.positive?
      attached_ids = TopicItem.where(topic_id: params[:exclude_topic_id].to_i, item_type: "MiruSnapshot").pluck(:item_id)
      snaps = snaps.where.not(id: attached_ids) if attached_ids.any?
    end
    snaps.limit(20).map { |s| snapshot_summary_hash(s) }.to_json
  end

  # 保存済みスナップショット取得（保存時点の .miru.json 本体付き）
  get "/api/snapshots/:id" do
    content_type :json
    snap = MiruSnapshot.find_by(id: params[:id])
    halt 404, { error: "Snapshot not found" }.to_json unless snap

    snapshot_detail_hash(snap).to_json
  end

  # 保存済みスナップショットの設定・吹き出しコメントを保ったまま、
  # RuQuery の最新データへ差し替えた .miru.json を返す（「その後の変化」確認用）
  get "/api/snapshots/:id/latest" do
    content_type :json
    snap = MiruSnapshot.find_by(id: params[:id])
    halt 404, { error: "Snapshot not found" }.to_json unless snap
    unless snap.live_source?
      halt 422, { error: "このスナップショットにはデータセットが紐づいていません" }.to_json
    end

    filters = (snap.source_filters.is_a?(Hash) ? snap.source_filters.dup : {})
    filters["dataset"] = snap.source_dataset if snap.source_dataset.present?
    # 最新追従時は終了日（to）とバッチ固定（batch_id）を外して、保存時点より後のデータも含める
    filters.delete("to")
    filters.delete(:to)
    filters.delete("batch_id")
    filters.delete(:batch_id)

    relation = Metric.filter(filters).chronological
    latest_json = Services::MetricExporter.new(relation).to_miru_json
    source_name = "#{snap.source_dataset.presence || 'ruquery'}_latest.json"

    snapshot_detail_hash(snap).merge(
      mode: "latest",
      record_count: relation.count,
      miru_json: snap.build_latest_miru_json(latest_json, source_name: source_name)
    ).to_json
  end

  # `/miru/` からスナップショットを新規保存
  post "/api/snapshots" do
    content_type :json
    payload = parse_json_body
    snap = MiruSnapshot.new(snapshot_attributes_from_payload(payload))

    if snap.save
      status 201
      snapshot_detail_hash(snap).to_json
    else
      status 422
      { error: snap.errors.full_messages.join(", ") }.to_json
    end
  end

  # `/miru/` から既存スナップショットを上書き更新
  put "/api/snapshots/:id" do
    content_type :json
    snap = MiruSnapshot.find_by(id: params[:id])
    halt 404, { error: "Snapshot not found" }.to_json unless snap

    payload = parse_json_body
    if snap.update(snapshot_attributes_from_payload(payload))
      snapshot_detail_hash(snap).to_json
    else
      status 422
      { error: snap.errors.full_messages.join(", ") }.to_json
    end
  end

  # --- Phase 3: 根拠資料リンク・プロジェクト・タスク連携 API ---

  # スナップショットに紐づく根拠資料・自動サジェスト候補・所属プロジェクト・関連タスクを返す
  get "/api/snapshots/:id/evidence" do
    content_type :json
    snap = MiruSnapshot.find_by(id: params[:id])
    halt 404, { error: "Snapshot not found" }.to_json unless snap

    links = snap.evidence_links.includes(:document).recent.map do |lnk|
      {
        id: lnk.id,
        document_id: lnk.document_id,
        document_title: lnk.document.title,
        doc_type: lnk.document.doc_type,
        reference_date: lnk.document.reference_date&.iso8601,
        anchor_label: lnk.anchor_label,
        note: lnk.note
      }
    end

    suggested = snap.suggested_documents(limit: 8).map do |entry|
      d = entry[:document]
      {
        id: d.id,
        title: d.title,
        doc_type: d.doc_type,
        reference_date: d.reference_date&.iso8601,
        tags: d.tags,
        reason: entry[:reason]
      }
    end

    topics = snap.topics.recent.map { |t| { id: t.id, title: t.title, status: t.status } }
    tasks = snap.tasks.ordered.map do |tk|
      {
        id: tk.id,
        title: tk.title,
        status: tk.status,
        due_on: tk.due_on&.iso8601,
        topic_id: tk.topic_id
      }
    end

    {
      snapshot_id: snap.id,
      annotations: snap.annotations.map { |a| a["text"].to_s.strip }.reject(&:empty?),
      links: links,
      suggested_documents: suggested,
      topics: topics,
      tasks: tasks
    }.to_json
  end

  post "/api/snapshots/:id/evidence" do
    content_type :json
    snap = MiruSnapshot.find_by(id: params[:id])
    halt 404, { error: "Snapshot not found" }.to_json unless snap

    payload = parse_json_body
    doc = Document.find_by(id: payload["document_id"])
    halt 422, { error: "資料が見つかりません" }.to_json unless doc

    link = snap.evidence_links.new(
      document: doc,
      anchor_label: payload["anchor_label"].to_s.strip,
      note: payload["note"].to_s.strip
    )
    if link.save
      status 201
      { id: link.id, document_id: doc.id, document_title: doc.title, anchor_label: link.anchor_label, note: link.note }.to_json
    else
      status 422
      { error: link.errors.full_messages.join(", ") }.to_json
    end
  end

  delete "/api/snapshots/:id/evidence/:link_id" do
    content_type :json
    link = EvidenceLink.find_by(id: params[:link_id], miru_snapshot_id: params[:id])
    halt 404, { error: "Evidence link not found" }.to_json unless link

    link.destroy!
    { status: "deleted", id: link.id }.to_json
  end

  get "/api/documents/search" do
    content_type :json
    docs = Document.recent
                   .search(params[:q].to_s.strip.presence)
                   .in_period(params[:from].presence, params[:to].presence)
    if params[:exclude_topic_id].to_i.positive?
      attached_ids = TopicItem.where(topic_id: params[:exclude_topic_id].to_i, item_type: "Document").pluck(:item_id)
      docs = docs.where.not(id: attached_ids) if attached_ids.any?
    end
    docs.limit(20).map do |d|
      {
        id: d.id,
        title: d.title,
        doc_type: d.doc_type,
        reference_date: d.reference_date&.iso8601,
        tags: d.tags
      }
    end.to_json
  end

  # Miru 連携用の単一資料メタデータ取得（/api/documents/search より後に定義）
  get "/api/documents/:id" do
    content_type :json
    doc = Document.find_by(id: params[:id])
    halt 404, { error: "Document not found" }.to_json unless doc

    {
      id: doc.id,
      title: doc.title,
      doc_type: doc.doc_type,
      file_name: doc.miru_filename,
      reference_date: doc.reference_date&.iso8601,
      miru_loadable: doc.miru_loadable?,
      raw_url: doc.stored_file? ? "/documents/#{doc.id}/raw" : nil
    }.to_json
  end

  get "/api/topics" do
    content_type :json
    Topic.active.recent.map { |t| { id: t.id, title: t.title, status: t.status } }.to_json
  end

  post "/api/topics/:id/items" do
    content_type :json
    topic = Topic.find_by(id: params[:id])
    halt 404, { error: "Topic not found" }.to_json unless topic

    payload = parse_json_body
    item_type = payload["item_type"].to_s
    halt 422, { error: "Unsupported item_type" }.to_json unless TopicItem::ALLOWED_TYPES.include?(item_type)

    record = Object.const_get(item_type).find_by(id: payload["item_id"])
    halt 404, { error: "Item not found" }.to_json unless record

    ti = topic.attach!(record)
    status 201
    { id: ti.id, topic_id: topic.id, topic_title: topic.title, item_type: ti.item_type, item_id: ti.item_id }.to_json
  end

  post "/api/tasks" do
    content_type :json
    payload = parse_json_body
    task = Task.new(
      title: payload["title"].to_s.strip,
      status: payload["status"].presence || "next",
      context: payload["context"].to_s.strip,
      due_on: payload["due_on"].presence,
      note: payload["note"].to_s.strip,
      topic_id: payload["topic_id"].presence,
      document_id: payload["document_id"].presence,
      miru_snapshot_id: payload["miru_snapshot_id"].presence
    )
    if task.save
      status 201
      { id: task.id, title: task.title, status: task.status, due_on: task.due_on&.iso8601 }.to_json
    else
      status 422
      { error: task.errors.full_messages.join(", ") }.to_json
    end
  end

  private

  def parse_json_body
    request.body.rewind
    raw = request.body.read
    raw.empty? ? {} : JSON.parse(raw)
  rescue JSON::ParserError
    halt 400, { error: "Invalid JSON payload" }.to_json
  end

  def snapshot_attributes_from_payload(payload)
    attrs = {}
    attrs[:title] = payload["title"].to_s.strip if payload.key?("title")
    attrs[:description] = payload["description"].to_s.strip if payload.key?("description")
    attrs[:tags] = payload["tags"].to_s.strip if payload.key?("tags")
    attrs[:source_dataset] = payload["source_dataset"].to_s.strip if payload.key?("source_dataset")
    attrs[:source_filters] = payload["source_filters"] if payload.key?("source_filters")
    if payload.key?("miru_json")
      val = payload["miru_json"]
      attrs[:miru_json] = val.is_a?(String) ? val : JSON.generate(val)
    end
    attrs
  end

  def snapshot_summary_hash(snap)
    {
      id: snap.id,
      title: snap.title,
      description: snap.description,
      chart_type: snap.chart_type,
      tags: snap.tags,
      source_dataset: snap.source_dataset,
      source_filters: snap.source_filters,
      snapshot_date: snap.snapshot_date&.iso8601,
      live_source: snap.live_source?,
      annotations_count: snap.annotations.size,
      updated_at: snap.updated_at&.iso8601
    }
  end

  def snapshot_detail_hash(snap)
    snapshot_summary_hash(snap).merge(
      mode: "snapshot",
      miru_json: snap.miru_json
    )
  end
end
