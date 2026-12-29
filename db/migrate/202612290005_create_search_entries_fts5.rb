# frozen_string_literal: true

class CreateSearchEntriesFts5 < ActiveRecord::Migration[8.1]
  def change
    # 日本語の部分一致検索をオフライン・追加拡張なしで実現するため
    # SQLite 標準の FTS5 + trigram トークナイザを使用します。
    create_virtual_table :search_entries, :fts5, [
      "item_type UNINDEXED",
      "item_id UNINDEXED",
      "title",
      "subtitle",
      "body",
      "tags",
      "reference_date UNINDEXED",
      "tokenize = 'trigram'"
    ]
  end
end
