# frozen_string_literal: true

class CreateLogEntriesAndFormats < ActiveRecord::Migration[8.1]
  def change
    create_table :log_entries do |t|
      t.references :import_batch, null: false, foreign_key: true
      t.datetime :occurred_at, null: false
      t.string :level, null: false, default: "INFO"
      t.string :component, null: false, default: ""
      t.text :message, null: false, default: ""
      t.text :context
      t.timestamps
    end

    add_index :log_entries, :occurred_at
    add_index :log_entries, :level
    add_index :log_entries, :component
    add_index :log_entries, %i[level occurred_at]
    add_index :log_entries, %i[import_batch_id occurred_at]

    create_table :log_formats do |t|
      t.string :name, null: false
      t.string :parser_type, null: false, default: "regex"
      t.text :pattern, null: false, default: ""
      t.text :options
      t.timestamps
    end

    add_index :log_formats, :name, unique: true
  end
end
