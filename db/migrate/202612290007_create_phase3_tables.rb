# frozen_string_literal: true

class CreatePhase3Tables < ActiveRecord::Migration[8.1]
  def change
    create_table :topics do |t|
      t.string :title, null: false
      t.text :summary, null: false, default: ""
      t.string :status, null: false, default: "active"

      t.timestamps
    end
    add_index :topics, :status

    create_table :topic_items do |t|
      t.references :topic, null: false, foreign_key: true
      t.string :item_type, null: false
      t.integer :item_id, null: false
      t.integer :position, null: false, default: 0

      t.timestamps
    end
    add_index :topic_items, %i[topic_id item_type item_id], unique: true, name: "idx_topic_items_unique"
    add_index :topic_items, %i[item_type item_id]

    create_table :evidence_links do |t|
      t.references :miru_snapshot, null: false, foreign_key: true
      t.references :document, null: false, foreign_key: true
      t.string :anchor_label, null: false, default: ""
      t.text :note, null: false, default: ""

      t.timestamps
    end

    create_table :tasks do |t|
      t.references :topic, null: true, foreign_key: true
      t.references :document, null: true, foreign_key: true
      t.references :miru_snapshot, null: true, foreign_key: true
      t.string :title, null: false
      t.string :status, null: false, default: "inbox"
      t.string :context, null: false, default: ""
      t.date :due_on
      t.text :note, null: false, default: ""
      t.datetime :completed_at

      t.timestamps
    end
    add_index :tasks, :status
    add_index :tasks, :due_on
  end
end
