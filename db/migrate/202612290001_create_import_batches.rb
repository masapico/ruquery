# frozen_string_literal: true

class CreateImportBatches < ActiveRecord::Migration[8.1]
  def change
    create_table :import_batches do |t|
      t.string :source_type, null: false
      t.string :file_name, null: false
      t.string :file_hash, null: false
      t.integer :record_count, null: false, default: 0
      t.string :status, null: false, default: "pending"
      t.text :error_message
      t.datetime :imported_at

      t.timestamps
    end

    add_index :import_batches, %i[source_type file_hash]
    add_index :import_batches, :imported_at
  end
end
