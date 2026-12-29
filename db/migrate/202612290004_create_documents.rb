# frozen_string_literal: true

class CreateDocuments < ActiveRecord::Migration[8.1]
  def change
    create_table :documents do |t|
      t.references :import_batch, null: true, foreign_key: true
      t.string :title, null: false
      t.string :doc_type, null: false, default: "note"
      t.string :file_path, null: false, default: ""
      t.date :reference_date
      t.text :body_text, null: false, default: ""
      t.string :tags, null: false, default: ""
      t.datetime :file_updated_at

      t.timestamps
    end

    add_index :documents, :doc_type
    add_index :documents, :reference_date
  end
end
