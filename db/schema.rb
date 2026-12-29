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

ActiveRecord::Schema[8.1].define(version: 202612290003) do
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

  add_foreign_key "metrics", "import_batches"
end
