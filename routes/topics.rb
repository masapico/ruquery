# frozen_string_literal: true

# ==============================================================================
# routes/topics.rb
# ------------------------------------------------------------------------------
# プロジェクト／案件（Topic）の一覧・詳細コックピット・アイテム紐づけ管理。
# ==============================================================================

class RuQueryApp < Sinatra::Base
  get "/topics" do
    @page_title = "プロジェクト"
    @status_filter = params[:status] == "archived" ? "archived" : "active"
    @topics = (@status_filter == "archived" ? Topic.archived : Topic.active).recent
    @active_count = Topic.active.count
    @archived_count = Topic.archived.count

    erb :"topics/index"
  end

  post "/topics" do
    topic = Topic.new(
      title: params[:title].to_s.strip,
      summary: params[:summary].to_s.strip,
      status: "active"
    )
    if topic.save
      session[:flash_notice] = "プロジェクト「#{topic.title}」を作成しました。"
      redirect "/topics/#{topic.id}"
    else
      session[:flash_alert] = "作成に失敗しました: #{topic.errors.full_messages.join(', ')}"
      redirect "/topics"
    end
  end

  get "/topics/:id" do
    @topic = Topic.find_by(id: params[:id])
    halt 404, "Topic not found" unless @topic

    @page_title = @topic.title

    @task_sort = %w[manual due status].include?(params[:task_sort]) ? params[:task_sort] : "manual"
    open_scope = @topic.tasks.open_tasks.includes(:document, :miru_snapshot)
    @open_tasks = case @task_sort
                  when "due" then open_scope.ordered
                  when "status" then open_scope.by_status_order
                  else open_scope.by_position
                  end
    @done_tasks = @topic.tasks.by_status("done").order(completed_at: :desc).limit(20)
    @snapshots = @topic.snapshots
    @documents = @topic.documents
    @import_batches = @topic.import_batches.to_a
    doc_batch_ids = @import_batches.select { |b| b.source_type == "document_file" }.map(&:id)
    @batch_documents = doc_batch_ids.any? ? Document.where(import_batch_id: doc_batch_ids).index_by(&:import_batch_id) : {}

    # 追加プルダウン用の候補（未登録のもの）
    attached_snap_ids = @topic.topic_items.where(item_type: "MiruSnapshot").pluck(:item_id)
    attached_doc_ids = @topic.topic_items.where(item_type: "Document").pluck(:item_id)
    attached_batch_ids = @topic.topic_items.where(item_type: "ImportBatch").pluck(:item_id)

    @available_snapshots = MiruSnapshot.where.not(id: attached_snap_ids).recent.limit(50)
    @available_documents = Document.where.not(id: attached_doc_ids).recent.limit(50)
    @available_batches = ImportBatch.succeeded.where.not(id: attached_batch_ids).recent.limit(50)

    erb :"topics/show"
  end

  post "/topics/:id/update" do
    topic = Topic.find_by(id: params[:id])
    halt 404, "Topic not found" unless topic

    if topic.update(
      title: params[:title].to_s.strip,
      summary: params[:summary].to_s,
      status: Topic::STATUSES.include?(params[:status]) ? params[:status] : topic.status
    )
      session[:flash_notice] = "プロジェクトを更新しました。"
    else
      session[:flash_alert] = "更新に失敗しました: #{topic.errors.full_messages.join(', ')}"
    end
    redirect "/topics/#{topic.id}"
  end

  post "/topics/:id/items" do
    topic = Topic.find_by(id: params[:id])
    halt 404, "Topic not found" unless topic

    item_type = params[:item_type].to_s
    item_id = params[:item_id].to_i
    if TopicItem::ALLOWED_TYPES.include?(item_type) && item_id.positive?
      record = Object.const_get(item_type).find_by(id: item_id)
      if record
        topic.attach!(record)
        session[:flash_notice] = "プロジェクトへ紐づけました。"
      end
    end
    redirect "/topics/#{topic.id}"
  end

  post "/topics/:id/items/remove" do
    topic = Topic.find_by(id: params[:id])
    halt 404, "Topic not found" unless topic

    ti = topic.topic_items.find_by(item_type: params[:item_type].to_s, item_id: params[:item_id].to_i)
    if ti
      ti.destroy!
      session[:flash_notice] = "プロジェクトからの紐づけを解除しました。"
    end
    redirect "/topics/#{topic.id}"
  end

  post "/topics/:id/delete" do
    topic = Topic.find_by(id: params[:id])
    if topic
      title = topic.title
      topic.destroy!
      session[:flash_notice] = "プロジェクト「#{title}」を削除しました（紐づくタスクは未所属として残っています）。"
    end
    redirect "/topics"
  end
end
