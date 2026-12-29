# frozen_string_literal: true

require_relative "test_helper"

class Phase3Test < Minitest::Test
  include Rack::Test::Methods
  include RuQueryTestHelper

  def app
    RuQueryApp
  end

  def sample_miru_json
    JSON.generate(
      format: "miru-project",
      version: 1,
      savedAt: "2026-10-20T00:00:00.000Z",
      source: { name: "sales.json", size: 100, sha256: nil, columns: %w[日付 金額・数値] },
      data: { encoding: "base64", bytes: Base64.strict_encode64("[]") },
      load: { format: "auto", encoding: "auto", tz: "JST", fyStart: 4 },
      columns: [],
      chart: {
        chartType: "line",
        labels: { title: "10月スパイク分析" },
        annotations: [
          { x: 1_792_022_400_000, y: 100_000, axis: "y", text: "大型プロモーション開始", dx: 0, dy: -20 }
        ]
      }
    )
  end

  def test_evidence_links_and_auto_suggestions_api
    snap = MiruSnapshot.create!(
      title: "10月スパイク分析",
      tags: "営業部, キャンペーン",
      source_dataset: "売上実績",
      miru_json: sample_miru_json
    )
    near_doc = Document.create!(
      title: "10月キャンペーン振り返り資料",
      doc_type: "pdf",
      reference_date: Date.new(2026, 10, 18),
      tags: "営業部",
      body_text: "キャンペーン開始後の反響まとめ"
    )
    Document.create!(
      title: "昨年の総務規定",
      doc_type: "pdf",
      reference_date: Date.new(2025, 1, 10),
      tags: "総務",
      body_text: "無関係な資料"
    )

    # サジェストに時期・タグが近い near_doc が含まれること
    get "/api/snapshots/#{snap.id}/evidence"
    assert last_response.ok?
    payload = JSON.parse(last_response.body)
    assert_equal 0, payload["links"].size
    assert_equal [near_doc.id], payload["suggested_documents"].map { |d| d["id"] }

    # 根拠資料を紐づけ
    post "/api/snapshots/#{snap.id}/evidence",
         JSON.generate(document_id: near_doc.id, anchor_label: "大型プロモーション開始", note: "初動の根拠"),
         { "CONTENT_TYPE" => "application/json" }
    assert_equal 201, last_response.status
    link_id = JSON.parse(last_response.body)["id"]

    # 紐づけ済みはサジェストから外れ、links に現れること
    get "/api/snapshots/#{snap.id}/evidence"
    after_link = JSON.parse(last_response.body)
    assert_equal 1, after_link["links"].size
    assert_equal "大型プロモーション開始", after_link["links"].first["anchor_label"]
    assert_empty after_link["suggested_documents"]

    # 資料詳細画面に逆リンクが表示されること
    get "/documents/#{near_doc.id}"
    assert last_response.ok?
    assert_includes last_response.body, "10月スパイク分析"

    # 紐づけ解除
    delete "/api/snapshots/#{snap.id}/evidence/#{link_id}"
    assert last_response.ok?
    assert_equal 0, EvidenceLink.count
  end

  def test_topics_and_lightweight_gtd_tasks_with_fts5
    snap = MiruSnapshot.create!(title: "四半期推移", miru_json: sample_miru_json)
    doc = Document.create!(title: "法務確認ガイドライン", doc_type: "note", body_text: "約款チェック手順")

    post "/topics", title: "生成AI導入プロジェクト", summary: "調達と約款整理を進める"
    assert last_response.redirect?
    topic = Topic.last

    # スナップショット・資料をプロジェクトへ紐づけ（重複登録してもエラーにならない）
    topic.attach!(snap)
    topic.attach!(snap)
    topic.attach!(doc)
    assert_equal 1, topic.snapshots.count
    assert_equal 1, topic.documents.count

    # タスク作成（プロジェクト＆資料に紐づけ）
    post "/tasks",
         title: "法務部門へ約款チェック依頼",
         status: "inbox",
         context: "@確認",
         due_on: "2026-12-31",
         topic_id: topic.id,
         document_id: doc.id
    assert last_response.redirect?
    task = Task.last
    assert_equal "inbox", task.status
    assert_nil task.completed_at

    # Inbox -> Done へ遷移すると completed_at が自動設定される
    post "/tasks/#{task.id}/status", status: "done"
    assert last_response.redirect?
    task.reload
    assert_equal "done", task.status
    refute_nil task.completed_at

    # プロジェクト・タスク画面が正常に描画されること
    get "/topics/#{topic.id}"
    assert last_response.ok?
    assert_includes last_response.body, "生成AI導入プロジェクト"
    assert_includes last_response.body, "法務確認ガイドライン"

    get "/tasks", status: "done"
    assert last_response.ok?
    assert_includes last_response.body, "法務部門へ約款チェック依頼"

    # FTS5 横断検索で Topic と Task がヒットすること
    res = Services::SearchIndex.search("約款チェック")
    assert_equal 1, res[:counts]["Task"]
    assert_equal 1, res[:counts]["Document"]

    topic_res = Services::SearchIndex.search("生成AI導入")
    assert_equal 1, topic_res[:counts]["Topic"]

    # プロジェクトを削除してもタスク自体は消えず未所属（topic_id: nil）で残ること
    post "/topics/#{topic.id}/delete"
    assert last_response.redirect?
    task.reload
    assert_nil task.topic_id
  end

  def test_topic_supports_many_items_and_search_pickers_exclude_attached
    topic = Topic.create!(title: "複数紐づけ案件")
    s1 = MiruSnapshot.create!(title: "売上グラフA", miru_json: sample_miru_json)
    s2 = MiruSnapshot.create!(title: "売上グラフB", miru_json: sample_miru_json)
    d1 = Document.create!(title: "議事録A", doc_type: "note", body_text: "A内容")
    d2 = Document.create!(title: "議事録B", doc_type: "note", body_text: "B内容")

    topic.attach!(s1)
    topic.attach!(d1)

    # exclude_topic_id で未登録の s2 / d2 だけが検索候補に出ること
    get "/api/snapshots/search", exclude_topic_id: topic.id, q: "売上グラフ"
    assert last_response.ok?
    assert_equal [s2.id], JSON.parse(last_response.body).map { |x| x["id"] }

    get "/api/documents/search", exclude_topic_id: topic.id, q: "議事録"
    assert last_response.ok?
    assert_equal [d2.id], JSON.parse(last_response.body).map { |x| x["id"] }

    # 2 件目も問題なく紐づけられること（1:n）
    topic.attach!(s2)
    topic.attach!(d2)
    assert_equal 2, topic.snapshots.count
    assert_equal 2, topic.documents.count
  end

  def test_task_edit_and_reordering_inside_topic
    topic = Topic.create!(title: "並び替えテスト案件")
    doc = Document.create!(title: "仕様書", doc_type: "note", body_text: "メモ")
    t1 = Task.create!(title: "タスク1", status: "next", topic: topic, due_on: Date.new(2026, 12, 30))
    t2 = Task.create!(title: "タスク2", status: "next", topic: topic, due_on: Date.new(2026, 12, 10))

    assert_equal [t1.id, t2.id], topic.tasks.open_tasks.by_position.pluck(:id)

    # 手動でタスク2を上へ移動
    post "/tasks/#{t2.id}/move", direction: "up", return_to: "/topics/#{topic.id}?task_sort=manual"
    assert last_response.redirect?
    assert_equal [t2.id, t1.id], topic.tasks.open_tasks.by_position.pluck(:id)

    # 期限順ソートでも表示できること
    get "/topics/#{topic.id}", task_sort: "due"
    assert last_response.ok?
    assert_operator last_response.body.index("タスク2"), :<, last_response.body.index("タスク1")

    # タスク編集画面と更新
    get "/tasks/#{t1.id}/edit", return_to: "/topics/#{topic.id}"
    assert last_response.ok?
    assert_includes last_response.body, "タスク1"

    post "/tasks/#{t1.id}/update",
         title: "タスク1（改訂）",
         status: "waiting",
         context: "@法務",
         due_on: "2027-01-15",
         note: "回答待ち",
         topic_id: topic.id,
         document_id: doc.id,
         return_to: "/topics/#{topic.id}"
    assert last_response.redirect?
    assert_includes last_response.location, "/topics/#{topic.id}"

    t1.reload
    assert_equal "タスク1（改訂）", t1.title
    assert_equal "waiting", t1.status
    assert_equal "@法務", t1.context
    assert_equal doc.id, t1.document_id
  end
end
