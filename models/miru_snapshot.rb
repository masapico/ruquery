# frozen_string_literal: true

# ==============================================================================
# models/miru_snapshot.rb
# ------------------------------------------------------------------------------
# Miru のスナップショット（.miru.json）を RuQuery の DB に蓄積・管理するモデル。
# - 保存時点のデータ・グラフ設定・吹き出しコメント（annotations）をそのまま保持
# - source_dataset / source_filters を紐づけておけば、同じグラフ設定＋コメントのまま
#   RuQuery 内の最新データで再描画（「その後の変化」の確認）が可能
# ==============================================================================

require "base64"
require "date"
require "json"
require "stringio"
require "zlib"

class MiruSnapshot < ActiveRecord::Base
  has_many :evidence_links, dependent: :destroy
  has_many :documents, through: :evidence_links
  has_many :topic_items, as: :item, dependent: :destroy
  has_many :topics, through: :topic_items
  has_many :tasks, dependent: :nullify

  serialize :source_filters, coder: JSON

  before_validation :extract_metadata_from_miru_json

  validates :title, :miru_json, presence: true
  validate :miru_json_must_be_valid_project

  after_commit :sync_search_index, on: %i[create update]
  after_commit :remove_from_search_index, on: :destroy

  scope :recent, -> { order(updated_at: :desc, id: :desc) }
  scope :by_dataset, ->(name) { name.present? ? where(source_dataset: name) : all }
  scope :by_tag, ->(tag) {
    return all if tag.blank?

    pattern = "%#{sanitize_sql_like(tag.to_s.strip)}%"
    where("tags LIKE ?", pattern)
  }
  scope :search, ->(query) {
    return all if query.blank?

    pattern = "%#{sanitize_sql_like(query.to_s.strip)}%"
    where(
      "title LIKE :q OR description LIKE :q OR comments_text LIKE :q OR tags LIKE :q OR source_dataset LIKE :q",
      q: pattern
    )
  }

  def self.all_tags
    where.not(tags: "").pluck(:tags)
         .flat_map { |t| t.split(/[,、\s]+/) }
         .map(&:strip)
         .reject(&:empty?)
         .uniq
         .sort
  end

  def parsed_project
    @parsed_project ||= JSON.parse(miru_json.to_s)
  rescue JSON::ParserError
    nil
  end

  def miru_json=(val)
    @parsed_project = nil
    super
  end

  def annotations
    list = parsed_project&.dig("chart", "annotations")
    list.is_a?(Array) ? list : []
  end

  def chart_type
    parsed_project&.dig("chart", "chartType").to_s
  end

  def tag_list
    tags.to_s.split(/[,、]+/).map(&:strip).reject(&:empty?)
  end

  def live_source?
    source_dataset.present? || (source_filters.is_a?(Hash) && source_filters.any?)
  end

  # 基準日（±30日）やタグ・タイトル共通語から関連資料候補を自動サジェストする（未リンクのみ）
  def suggested_documents(limit: 8)
    linked_ids = evidence_links.pluck(:document_id)
    candidates = Document.recent
    candidates = candidates.where.not(id: linked_ids) if linked_ids.any?

    anchor = snapshot_date || Date.today
    date_from = anchor - 30
    date_to = anchor + 30
    snap_tags = tag_list.map(&:downcase)

    scored = candidates.limit(200).filter_map do |doc|
      score = 0
      reasons = []

      if doc.reference_date && doc.reference_date.between?(date_from, date_to)
        diff = (doc.reference_date - anchor).to_i.abs
        score += (35 - diff)
        reasons << (diff.zero? ? "同日" : "±#{diff}日")
      end

      common_tags = doc.tag_list.map(&:downcase) & snap_tags
      if common_tags.any?
        score += common_tags.size * 25
        reasons << "タグ一致: #{common_tags.join(', ')}"
      end

      if source_dataset.present? && (doc.title.include?(source_dataset) || doc.tags.include?(source_dataset))
        score += 15
        reasons << "データ種別一致"
      end

      next if score <= 0

      { document: doc, score: score, reason: reasons.join(" / ") }
    end

    scored.sort_by { |s| [-s[:score], -(s[:document].reference_date&.jd || 0)] }.first(limit)
  end

  # 保存時のグラフ設定・吹き出しコメントを保ったまま、最新データ（JSON 文字列）を
  # gzip+base64 で同梱した .miru.json 文字列を生成する。
  # chart.range.to を外すことで、保存時点の右側に伸びた最新期間も自然に描画される。
  def build_latest_miru_json(latest_json_str, source_name: nil)
    proj = JSON.parse(miru_json)
    raw_bytes = latest_json_str.to_s.encode(Encoding::UTF_8).b

    io = StringIO.new
    gz = Zlib::GzipWriter.new(io)
    gz.write(raw_bytes)
    gz.close

    proj["data"] = {
      "encoding" => "gzip+base64",
      "bytes" => Base64.strict_encode64(io.string)
    }
    proj["source"] ||= {}
    proj["source"]["name"] = source_name if source_name.present?
    proj["source"]["size"] = raw_bytes.bytesize
    proj["source"]["sha256"] = nil

    if proj["chart"].is_a?(Hash) && proj["chart"]["range"].is_a?(Hash)
      proj["chart"]["range"]["to"] = nil
    end

    JSON.generate(proj)
  end

  private

  def extract_metadata_from_miru_json
    proj = parsed_project
    return unless proj.is_a?(Hash)

    if title.blank?
      chart_title = proj.dig("chart", "labels", "title").to_s.strip
      source_name = proj.dig("source", "name").to_s.strip
      self.title = chart_title.presence || source_name.presence || "無題のスナップショット"
    end

    if description.blank?
      self.description = proj.dig("chart", "labels", "subtitle").to_s.strip
    end

    notes = Array(proj.dig("chart", "annotations"))
              .map { |a| a.is_a?(Hash) ? a["text"].to_s.strip : "" }
              .reject(&:empty?)
    self.comments_text = notes.join("\n")

    if snapshot_date.blank?
      saved_at = proj["savedAt"].to_s
      self.snapshot_date = begin
        saved_at.present? ? Date.parse(saved_at) : Date.today
      rescue Date::Error
        Date.today
      end
    end
  end

  def miru_json_must_be_valid_project
    return if miru_json.blank?

    proj = parsed_project
    unless proj.is_a?(Hash) && proj["format"] == "miru-project"
      errors.add(:miru_json, "は有効な Miru スナップショット（.miru.json）ではありません")
    end
  end

  def sync_search_index
    Services::SearchIndex.upsert!(self)
  end

  def remove_from_search_index
    Services::SearchIndex.remove!("MiruSnapshot", id)
  end
end
