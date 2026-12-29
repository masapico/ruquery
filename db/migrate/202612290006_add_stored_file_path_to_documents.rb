# frozen_string_literal: true

class AddStoredFilePathToDocuments < ActiveRecord::Migration[8.1]
  def change
    add_column :documents, :stored_file_path, :string, null: false, default: ""
  end
end
