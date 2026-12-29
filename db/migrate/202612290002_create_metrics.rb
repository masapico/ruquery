# frozen_string_literal: true

class CreateMetrics < ActiveRecord::Migration[8.1]
  def change
    create_table :metrics do |t|
      t.references :import_batch, null: false, foreign_key: true
      t.string :dataset_name, null: false
      t.date :recorded_on, null: false
      t.string :category, null: false, default: ""
      t.string :sub_category, null: false, default: ""
      t.string :title, null: false, default: ""
      t.decimal :amount, precision: 15, scale: 2, null: false, default: 0
      t.text :metadata

      t.timestamps
    end

    add_index :metrics, :recorded_on
    add_index :metrics, :dataset_name
    add_index :metrics, :category
    add_index :metrics, %i[dataset_name recorded_on]
  end
end
