# frozen_string_literal: true

# ==============================================================================
# models/metric.rb
# ------------------------------------------------------------------------------
# Phase 1 の中核となる定期数値データモデル（テーブル: metrics）。
# Web 画面からも IRB コンソールからも同じ scope チェーンで快適に分析できるよう設計しています。
#
# IRB 利用例:
#   Metric.dataset("売上実績").by_category("営業部").in_period(30.days.ago..Date.today).sum(:amount)
# ==============================================================================

class Metric < ActiveRecord::Base
  belongs_to :import_batch

  # ActiveRecord 7.1+ / 8 の書式: text カラムを JSON として自動シリアライズ / デシリアライズする
  # （Ruby 2 時代の `serialize :metadata, JSON` から `coder: JSON` のキーワード引数形式に変わった）
  serialize :metadata, coder: JSON

  validates :dataset_name, :recorded_on, presence: true
  validates :amount, numericality: true

  after_commit :sync_search_index, on: %i[create update]
  after_commit :remove_from_search_index, on: :destroy

  # 新しい順 / 古い順
  scope :recent, -> { order(recorded_on: :desc, id: :desc) }
  scope :chronological, -> { order(recorded_on: :asc, id: :asc) }

  # 条件が空（nil や ""）なら絞り込まず全件（all）を返すため、メソッドチェーンが途切れない
  scope :dataset, ->(name) { name.present? ? where(dataset_name: name) : all }
  scope :by_category, ->(cat) { cat.present? ? where(category: cat) : all }
  scope :by_batch, ->(batch_id) { batch_id.to_i.positive? ? where(import_batch_id: batch_id.to_i) : all }

  # 期間絞り込み:
  #   in_period("2026-12-01", "2026-12-31") の 2 引数形式にも、
  #   in_period(30.days.ago..Date.today) の Range 形式にも対応
  scope :in_period, ->(from = nil, to = nil) {
    if from.is_a?(Range)
      to = from.end
      from = from.begin
    end

    rel = all
    rel = rel.where("recorded_on >= ?", Metric.parse_date(from)) if from.present?
    rel = rel.where("recorded_on <= ?", Metric.parse_date(to)) if to.present?
    rel
  }

  # キーワード部分一致検索（SQL のワイルドカード文字 % / _ を sanitize_sql_like で安全にエスケープ）
  scope :search, ->(query) {
    return all if query.blank?

    pattern = "%#{sanitize_sql_like(query.to_s.strip)}%"
    where(
      "title LIKE :q OR category LIKE :q OR sub_category LIKE :q OR dataset_name LIKE :q OR metadata LIKE :q",
      q: pattern
    )
  }

  # フィルタ用のデータ種別一覧を取得
  def self.datasets
    distinct.order(:dataset_name).pluck(:dataset_name)
  end

  # フィルタ用のカテゴリ一覧を取得（データ種別が指定されればその中から抽出）
  def self.categories(dataset_name = nil)
    dataset(dataset_name).where.not(category: "").distinct.order(:category).pluck(:category)
  end

  # 画面からの検索パラメータ（String キーでも Symbol キーでも可）をまとめて scope チェーンへ流す
  def self.filter(params = {})
    p = params.transform_keys(&:to_sym)
    all
      .dataset(p[:dataset])
      .by_category(p[:category])
      .by_batch(p[:batch_id])
      .in_period(p[:from], p[:to])
      .search(p[:q])
  end

  # Date / Time / String のいずれが渡されても Date に揃える補助メソッド
  def self.parse_date(value)
    return value if value.is_a?(Date)
    return value.to_date if value.respond_to?(:to_date)

    Date.parse(value.to_s)
  end

  private

  def sync_search_index
    Services::SearchIndex.upsert!(self)
  end

  def remove_from_search_index
    Services::SearchIndex.remove!("Metric", id)
  end
end
