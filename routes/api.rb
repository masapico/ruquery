# frozen_string_literal: true

# ==============================================================================
# routes/api.rb
# ------------------------------------------------------------------------------
# ダッシュボードおよび `/miru/` 連携ブリッジ向けの軽量 JSON API。
# ==============================================================================

class RuQueryApp < Sinatra::Base
  get "/api/timeseries" do
    content_type :json

    # ActiveRecord の scope をチェーンして対象レコードを絞り込み、集計サービスへ委譲
    relation = Metric.dataset(params[:dataset]).by_category(params[:category])
    aggregator = Services::TimeSeriesAggregator.new(
      relation,
      granularity: params[:granularity].presence || "day",
      preset: params[:preset].presence || "90d",
      from: params[:from],
      to: params[:to],
      stacked: params[:stacked] == "1" || params[:stacked] == "true",
      moving_average: params[:moving_average] == "1" || params[:moving_average] == "true",
      compare_prev_year: params[:compare_prev_year] == "1" || params[:compare_prev_year] == "true"
    )

    aggregator.call.to_json
  end

  # `/miru/` 連携バー用のデータセット・カテゴリ一覧
  get "/api/datasets" do
    content_type :json
    {
      datasets: Metric.datasets,
      categories: Metric.categories(params[:dataset].presence)
    }.to_json
  end

  # `/miru/` へそのまま流し込めるフラット JSON 配列を返す
  get "/api/records.json" do
    content_type :json
    filters = {
      q: params[:q].to_s.strip.presence,
      dataset: params[:dataset].to_s.strip.presence,
      category: params[:category].to_s.strip.presence,
      from: params[:from].to_s.strip.presence,
      to: params[:to].to_s.strip.presence
    }.compact

    relation = Metric.filter(filters).chronological
    Services::MetricExporter.new(relation).to_miru_json
  end

  # 保存済みスナップショット一覧（メタデータ）
  get "/api/snapshots" do
    content_type :json
    MiruSnapshot.recent.limit(100).map { |s| snapshot_summary_hash(s) }.to_json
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
    # 最新追従時は終了日（to）を外して、保存時点より後のデータも含める
    filters.delete("to")
    filters.delete(:to)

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
