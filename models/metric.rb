# frozen_string_literal: true

class Metric < ActiveRecord::Base
  belongs_to :import_batch

  serialize :metadata, coder: JSON

  validates :dataset_name, :recorded_on, presence: true
  validates :amount, numericality: true

  scope :recent, -> { order(recorded_on: :desc, id: :desc) }
  scope :chronological, -> { order(recorded_on: :asc, id: :asc) }
  scope :dataset, ->(name) { name.present? ? where(dataset_name: name) : all }
  scope :by_category, ->(cat) { cat.present? ? where(category: cat) : all }

  scope :in_period, ->(from = nil, to = nil) {
    if from.is_a?(Range)
      to = from.end
      from = from.begin
    end

    rel = all
    rel = rel.where("recorded_on >= ?", parse_date(from)) if from.present?
    rel = rel.where("recorded_on <= ?", parse_date(to)) if to.present?
    rel
  }

  scope :search, ->(query) {
    return all if query.blank?

    pattern = "%#{sanitize_sql_like(query.to_s.strip)}%"
    where(
      "title LIKE :q OR category LIKE :q OR sub_category LIKE :q OR dataset_name LIKE :q OR metadata LIKE :q",
      q: pattern
    )
  }

  def self.datasets
    distinct.order(:dataset_name).pluck(:dataset_name)
  end

  def self.categories(dataset_name = nil)
    dataset(dataset_name).where.not(category: "").distinct.order(:category).pluck(:category)
  end

  def self.filter(params = {})
    p = params.transform_keys(&:to_sym)
    all
      .dataset(p[:dataset])
      .by_category(p[:category])
      .in_period(p[:from], p[:to])
      .search(p[:q])
  end

  def self.parse_date(value)
    return value if value.is_a?(Date)
    return value.to_date if value.respond_to?(:to_date)

    Date.parse(value.to_s)
  end
  private_class_method :parse_date
end
