# frozen_string_literal: true

# ==============================================================================
# routes/snapshots.rb
# ------------------------------------------------------------------------------
# Miru スナップショット（.miru.json）の一覧・アップロード登録・ダウンロード・削除。
# 各スナップショットからワンクリックで `/miru/`（保存時点 / 最新データ追従）へ遷移できます。
# ==============================================================================

class RuQueryApp < Sinatra::Base
  get "/snapshots" do
    @page_title = "分析スナップショット"
    @q = params[:q].to_s.strip.presence
    @tag = params[:tag].to_s.strip.presence
    @dataset = params[:dataset].to_s.strip.presence

    @snapshots = MiruSnapshot.recent
                             .search(@q)
                             .by_tag(@tag)
                             .by_dataset(@dataset)
                             .limit(100)
    @all_tags = MiruSnapshot.all_tags
    @datasets = Metric.datasets
    @flash_notice = session.delete(:flash_notice)
    @flash_alert = session.delete(:flash_alert)

    erb :"snapshots/index"
  end

  # ローカルの .miru.json ファイルをフォームから直接アップロード登録
  post "/snapshots" do
    upload = params[:file]
    unless upload.is_a?(Hash) && upload[:tempfile]
      session[:flash_alert] = "登録する .miru.json ファイルを選択してください。"
      redirect "/snapshots"
    end

    raw = File.read(upload[:tempfile].path, encoding: "UTF-8")
    snap = MiruSnapshot.new(
      title: params[:title].to_s.strip,
      description: params[:description].to_s.strip,
      tags: params[:tags].to_s.strip,
      source_dataset: params[:source_dataset].to_s.strip,
      miru_json: raw
    )

    if snap.save
      session[:flash_notice] = "スナップショット「#{snap.title}」を登録しました。"
    else
      session[:flash_alert] = "登録に失敗しました: #{snap.errors.full_messages.join(', ')}"
    end
  rescue StandardError => e
    session[:flash_alert] = "登録に失敗しました: #{e.message}"
  ensure
    redirect "/snapshots" unless response.redirect?
  end

  get "/snapshots/:id/download" do
    snap = MiruSnapshot.find_by(id: params[:id])
    halt 404, "Snapshot not found" unless snap

    safe_name = snap.title.gsub(/[\\\/:*?"<>|]/, "_").strip
    safe_name = "snapshot_#{snap.id}" if safe_name.empty?

    content_type "application/json; charset=utf-8"
    attachment "#{safe_name}.miru.json"
    snap.miru_json
  end

  post "/snapshots/:id/delete" do
    snap = MiruSnapshot.find_by(id: params[:id])
    if snap
      title = snap.title
      snap.destroy!
      session[:flash_notice] = "スナップショット「#{title}」を削除しました。"
    else
      session[:flash_alert] = "指定されたスナップショットが見つかりませんでした。"
    end
    redirect "/snapshots"
  end
end
