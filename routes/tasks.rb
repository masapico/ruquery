# frozen_string_literal: true

# ==============================================================================
# routes/tasks.rb
# ------------------------------------------------------------------------------
# 軽量 GTD タスク管理（/tasks）。
# 5 ステータス（inbox / next / waiting / someday / done）の切替と、
# プロジェクト・資料・Miru スナップショットへの紐づけを扱います。
# ==============================================================================

class RuQueryApp < Sinatra::Base
  get "/tasks" do
    @page_title = "タスク (GTD)"
    @status = params[:status].to_s.strip.presence || "next"
    @status = "next" unless Task::STATUSES.include?(@status) || @status == "all"
    @topic_id = params[:topic_id].to_s.strip.presence
    @context = params[:context].to_s.strip.presence
    @highlight_id = params[:highlight].to_i

    base = Task.by_topic(@topic_id).by_context(@context)
    @counts = Task::STATUSES.each_with_object({}) { |st, h| h[st] = base.where(status: st).count }

    @tasks = (@status == "all" ? base : base.by_status(@status))
               .includes(:topic, :document, :miru_snapshot)
               .ordered
               .limit(200)

    @topics = Topic.active.recent
    @all_contexts = Task.all_contexts

    erb :"tasks/index"
  end

  post "/tasks" do
    task = Task.new(
      title: params[:title].to_s.strip,
      status: Task::STATUSES.include?(params[:status]) ? params[:status] : "inbox",
      context: params[:context].to_s.strip,
      due_on: parse_date_param(params[:due_on]),
      note: params[:note].to_s.strip,
      topic_id: params[:topic_id].to_s.strip.presence,
      document_id: params[:document_id].to_s.strip.presence,
      miru_snapshot_id: params[:miru_snapshot_id].to_s.strip.presence
    )

    if task.save
      session[:flash_notice] = "タスク「#{task.title}」を追加しました。"
    else
      session[:flash_alert] = "追加に失敗しました: #{task.errors.full_messages.join(', ')}"
    end

    redirect safe_return_to("/tasks?status=#{task.status}")
  end

  post "/tasks/:id/status" do
    task = Task.find_by(id: params[:id])
    halt 404, "Task not found" unless task

    new_status = params[:status].to_s.strip
    if Task::STATUSES.include?(new_status)
      task.update!(status: new_status)
      session[:flash_notice] = "「#{task.title}」を #{task.status_label} に変更しました。"
    end

    redirect safe_return_to("/tasks?status=#{params[:from_status].presence || 'next'}")
  end

  get "/tasks/:id/edit" do
    @task = Task.find_by(id: params[:id])
    halt 404, "Task not found" unless @task

    @page_title = "タスク編集"
    @return_to = safe_return_to("/tasks?status=#{@task.status}")
    @topics = Topic.recent
    @documents = Document.recent.limit(100)
    @snapshots = MiruSnapshot.recent.limit(100)

    erb :"tasks/edit"
  end

  post "/tasks/:id/update" do
    task = Task.find_by(id: params[:id])
    halt 404, "Task not found" unless task

    attrs = {
      title: params[:title].to_s.strip,
      status: Task::STATUSES.include?(params[:status]) ? params[:status] : task.status,
      context: params[:context].to_s.strip,
      due_on: parse_date_param(params[:due_on], invalid: task.due_on),
      note: params[:note].to_s.strip,
      topic_id: params[:topic_id].to_s.strip.presence,
      document_id: params[:document_id].to_s.strip.presence,
      miru_snapshot_id: params[:miru_snapshot_id].to_s.strip.presence
    }
    if task.update(attrs)
      session[:flash_notice] = "タスク「#{task.title}」を更新しました。"
      redirect safe_return_to("/tasks?status=#{task.status}")
    else
      session[:flash_alert] = "更新に失敗しました: #{task.errors.full_messages.join(', ')}"
      redirect "/tasks/#{task.id}/edit"
    end
  end

  post "/tasks/:id/move" do
    task = Task.find_by(id: params[:id])
    halt 404, "Task not found" unless task

    task.move_in_topic!(params[:direction])
    redirect safe_return_to(task.topic_id ? "/topics/#{task.topic_id}" : "/tasks")
  end

  post "/tasks/:id/delete" do
    task = Task.find_by(id: params[:id])
    if task
      title = task.title
      task.destroy!
      session[:flash_notice] = "タスク「#{title}」を削除しました。"
    end
    redirect safe_return_to("/tasks")
  end
end
