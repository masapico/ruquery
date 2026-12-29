# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 202612290010) do
  create_table "dashboard_widgets", force: :cascade do |t|
    t.string "title", null: false
    t.string "widget_type", null: false
    t.string "width", default: "half", null: false
    t.integer "position", default: 0, null: false
    t.text "config"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["position"], name: "index_dashboard_widgets_on_position"
  end

  create_table "documents", force: :cascade do |t|
    t.integer "import_batch_id"
    t.string "title", null: false
    t.string "doc_type", default: "note", null: false
    t.string "file_path", default: "", null: false
    t.date "reference_date"
    t.text "body_text", default: "", null: false
    t.string "tags", default: "", null: false
    t.datetime "file_updated_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "stored_file_path", default: "", null: false
    t.index ["doc_type"], name: "index_documents_on_doc_type"
    t.index ["import_batch_id"], name: "index_documents_on_import_batch_id"
    t.index ["reference_date"], name: "index_documents_on_reference_date"
  end

  create_table "evidence_links", force: :cascade do |t|
    t.integer "miru_snapshot_id", null: false
    t.integer "document_id", null: false
    t.string "anchor_label", default: "", null: false
    t.text "note", default: "", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["document_id"], name: "index_evidence_links_on_document_id"
    t.index ["miru_snapshot_id"], name: "index_evidence_links_on_miru_snapshot_id"
  end

  create_table "import_batches", force: :cascade do |t|
    t.string "source_type", null: false
    t.string "file_name", null: false
    t.string "file_hash", null: false
    t.integer "record_count", default: 0, null: false
    t.string "status", default: "pending", null: false
    t.text "error_message"
    t.datetime "imported_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["imported_at"], name: "index_import_batches_on_imported_at"
    t.index ["source_type", "file_hash"], name: "index_import_batches_on_source_type_and_file_hash"
  end

  create_table "log_entries", force: :cascade do |t|
    t.integer "import_batch_id", null: false
    t.datetime "occurred_at", null: false
    t.string "level", default: "INFO", null: false
    t.string "component", default: "", null: false
    t.text "message", default: "", null: false
    t.text "context"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["component"], name: "index_log_entries_on_component"
    t.index ["import_batch_id", "occurred_at"], name: "index_log_entries_on_import_batch_id_and_occurred_at"
    t.index ["import_batch_id"], name: "index_log_entries_on_import_batch_id"
    t.index ["level", "occurred_at"], name: "index_log_entries_on_level_and_occurred_at"
    t.index ["level"], name: "index_log_entries_on_level"
    t.index ["occurred_at"], name: "index_log_entries_on_occurred_at"
  end

  create_table "log_formats", force: :cascade do |t|
    t.string "name", null: false
    t.string "parser_type", default: "regex", null: false
    t.text "pattern", default: "", null: false
    t.text "options"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["name"], name: "index_log_formats_on_name", unique: true
  end

  create_table "metrics", force: :cascade do |t|
    t.integer "import_batch_id", null: false
    t.string "dataset_name", null: false
    t.date "recorded_on", null: false
    t.string "category", default: "", null: false
    t.string "sub_category", default: "", null: false
    t.string "title", default: "", null: false
    t.decimal "amount", precision: 15, scale: 2, default: "0.0", null: false
    t.text "metadata"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["category"], name: "index_metrics_on_category"
    t.index ["dataset_name", "recorded_on"], name: "index_metrics_on_dataset_name_and_recorded_on"
    t.index ["dataset_name"], name: "index_metrics_on_dataset_name"
    t.index ["import_batch_id"], name: "index_metrics_on_import_batch_id"
    t.index ["recorded_on"], name: "index_metrics_on_recorded_on"
  end

  create_table "miru_snapshots", force: :cascade do |t|
    t.string "title", null: false
    t.text "description", default: "", null: false
    t.text "miru_json", null: false
    t.text "comments_text", default: "", null: false
    t.string "source_dataset", default: "", null: false
    t.text "source_filters"
    t.date "snapshot_date"
    t.string "tags", default: "", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["snapshot_date"], name: "index_miru_snapshots_on_snapshot_date"
    t.index ["source_dataset"], name: "index_miru_snapshots_on_source_dataset"
  end

  create_table "tasks", force: :cascade do |t|
    t.integer "topic_id"
    t.integer "document_id"
    t.integer "miru_snapshot_id"
    t.string "title", null: false
    t.string "status", default: "inbox", null: false
    t.string "context", default: "", null: false
    t.date "due_on"
    t.text "note", default: "", null: false
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "position", default: 0, null: false
    t.index ["document_id"], name: "index_tasks_on_document_id"
    t.index ["due_on"], name: "index_tasks_on_due_on"
    t.index ["miru_snapshot_id"], name: "index_tasks_on_miru_snapshot_id"
    t.index ["status"], name: "index_tasks_on_status"
    t.index ["topic_id", "position"], name: "index_tasks_on_topic_id_and_position"
    t.index ["topic_id"], name: "index_tasks_on_topic_id"
  end

  create_table "topic_items", force: :cascade do |t|
    t.integer "topic_id", null: false
    t.string "item_type", null: false
    t.integer "item_id", null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["item_type", "item_id"], name: "index_topic_items_on_item_type_and_item_id"
    t.index ["topic_id", "item_type", "item_id"], name: "idx_topic_items_unique", unique: true
    t.index ["topic_id"], name: "index_topic_items_on_topic_id"
  end

  create_table "topics", force: :cascade do |t|
    t.string "title", null: false
    t.text "summary", default: "", null: false
    t.string "status", default: "active", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["status"], name: "index_topics_on_status"
  end

  add_foreign_key "documents", "import_batches"
  add_foreign_key "evidence_links", "documents"
  add_foreign_key "evidence_links", "miru_snapshots"
  add_foreign_key "log_entries", "import_batches"
  add_foreign_key "metrics", "import_batches"
  add_foreign_key "tasks", "documents"
  add_foreign_key "tasks", "miru_snapshots"
  add_foreign_key "tasks", "topics"
  add_foreign_key "topic_items", "topics"

  # Virtual tables defined in this database.
  # Note that virtual tables may not work with other database engines. Be careful if changing database.
  create_virtual_table "search_entries", "fts5", ["item_type UNINDEXED", "item_id UNINDEXED", "title", "subtitle", "body", "tags", "reference_date UNINDEXED", "tokenize = 'trigram'"]
end
