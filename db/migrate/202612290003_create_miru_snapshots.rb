# frozen_string_literal: true

class CreateMiruSnapshots < ActiveRecord::Migration[8.1]
  def change
    create_table :miru_snapshots do |t|
      t.string :title, null: false
      t.text :description, null: false, default: ""
      t.text :miru_json, null: false
      t.text :comments_text, null: false, default: ""
      t.string :source_dataset, null: false, default: ""
      t.text :source_filters
      t.date :snapshot_date
      t.string :tags, null: false, default: ""

      t.timestamps
    end

    add_index :miru_snapshots, :snapshot_date
    add_index :miru_snapshots, :source_dataset
  end
end
