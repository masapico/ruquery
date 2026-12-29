# frozen_string_literal: true

class CreateDashboardWidgets < ActiveRecord::Migration[8.1]
  def change
    create_table :dashboard_widgets do |t|
      t.string :title, null: false
      t.string :widget_type, null: false
      t.string :width, null: false, default: "half"
      t.integer :position, null: false, default: 0
      t.text :config

      t.timestamps
    end

    add_index :dashboard_widgets, :position
  end
end
