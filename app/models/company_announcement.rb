# frozen_string_literal: true

class CompanyAnnouncement < ApplicationRecord
  MAX_TITLE_LENGTH = 160
  MAX_BODY_LENGTH = 5000

  AUDIENCES = %w[team partners all].freeze
  AUDIENCE_LABELS = {
    "team"     => "Team Only",
    "partners" => "Connected Partners",
    "all"      => "Team & Partners"
  }.freeze

  CATEGORIES = %w[general billing urgent].freeze
  CATEGORY_LABELS = {
    "general" => "General",
    "billing" => "Billing & Tax",
    "urgent"  => "Important"
  }.freeze

  belongs_to :company
  belongs_to :author, class_name: "User", optional: true
  has_many :reads, class_name: "CompanyAnnouncementRead", dependent: :destroy

  before_validation :normalize_fields

  validates :author_name, presence: true, length: { maximum: 150 }
  validates :title,
            presence: { message: "cannot be blank" },
            length: { maximum: MAX_TITLE_LENGTH }
  validates :body,
            presence: { message: "cannot be blank" },
            length: { maximum: MAX_BODY_LENGTH }
  validates :audience, inclusion: { in: AUDIENCES }
  validates :category, inclusion: { in: CATEGORIES }
  validates :published_at, presence: true
  validate :company_must_be_active

  scope :ordered_feed, -> { order(pinned: :desc, published_at: :desc, id: :desc) }

  def self.member_company_ids_for(user)
    return [] unless user

    user.accessible_companies.pluck(:id)
  end

  def self.partner_company_ids_for(user, member_cids = nil)
    return [] unless user

    member_cids ||= member_company_ids_for(user)
    owner_uids = if member_cids.any?
                   Company.active.where(id: member_cids).where.not(user_id: nil).pluck(:user_id)
                 else
                   []
                 end
    relevant_uids = ([ user.id ] + owner_uids).uniq

    outbound_cids = Network.approved.where(user_id: relevant_uids).pluck(:company_id)
    inbound_uids = member_cids.any? ? Network.approved.where(company_id: member_cids).pluck(:user_id) : []
    inbound_cids = inbound_uids.any? ? Company.active.where(user_id: inbound_uids).pluck(:id) : []

    candidate_ids = (outbound_cids + inbound_cids).compact.uniq - member_cids
    return [] if candidate_ids.empty?

    Company.active.where(id: candidate_ids).pluck(:id)
  end

  def self.visible_to(user)
    return none unless user

    member_cids = member_company_ids_for(user)
    partner_cids = partner_company_ids_for(user, member_cids)

    base = joins(:company).merge(Company.active)

    if member_cids.any? && partner_cids.any?
      base.where(
        "company_announcements.company_id IN (:mcids) OR (company_announcements.company_id IN (:pcids) AND company_announcements.audience IN (:paud))",
        mcids: member_cids,
        pcids: partner_cids,
        paud: %w[partners all]
      )
    elsif member_cids.any?
      base.where(company_id: member_cids)
    elsif partner_cids.any?
      base.where(company_id: partner_cids, audience: %w[partners all])
    else
      none
    end
  end

  def self.unread_count_for(user)
    return 0 unless user

    visible_to(user)
      .where.not(id: CompanyAnnouncementRead.where(user_id: user.id).select(:company_announcement_id))
      .count
  end

  def self.mark_all_read_for!(user, scope = nil)
    return 0 unless user&.persisted?

    target_scope = scope || visible_to(user)
    unread_ids = target_scope
      .where.not(id: CompanyAnnouncementRead.where(user_id: user.id).select(:company_announcement_id))
      .pluck(:id)
    return 0 if unread_ids.empty?

    now = Time.current
    rows = unread_ids.map do |aid|
      { company_announcement_id: aid, user_id: user.id, read_at: now }
    end
    CompanyAnnouncementRead.insert_all(rows, unique_by: :index_company_announcement_reads_uniqueness)
    unread_ids.size
  end

  def mark_read_by!(user)
    return nil unless user&.persisted?

    reads.find_or_create_by!(user_id: user.id) do |record|
      record.read_at = Time.current
    end
  rescue ActiveRecord::RecordNotUnique
    reads.find_by(user_id: user.id)
  end

  def audience_label
    AUDIENCE_LABELS[audience] || audience.to_s.titleize
  end

  def category_label
    CATEGORY_LABELS[category] || category.to_s.titleize
  end

  def display_author_name
    author_name.presence || author&.display_name.presence || "Deleted User"
  end

  def manageable_by?(user)
    company.present? && !company.tombstoned? && company.manager?(user)
  end

  def recipient_users
    return User.none if company.nil? || company.tombstoned?

    recipient_uids = []

    if %w[team all].include?(audience)
      recipient_uids << company.user_id if company.user_id.present?
      recipient_uids.concat(company.company_memberships.pluck(:user_id))
    end

    if %w[partners all].include?(audience)
      outbound_cids = company.user_id.present? ? Network.approved.where(user_id: company.user_id).pluck(:company_id) : []
      inbound_uids = Network.approved.where(company_id: company.id).pluck(:user_id)
      inbound_cids = inbound_uids.any? ? Company.active.where(user_id: inbound_uids).pluck(:id) : []

      partner_cids = Company.active.where(id: (outbound_cids + inbound_cids).compact.uniq).where.not(id: company.id).pluck(:id)
      recipient_uids.concat(inbound_uids)
      if partner_cids.any?
        recipient_uids.concat(Company.active.where(id: partner_cids).where.not(user_id: nil).pluck(:user_id))
        recipient_uids.concat(CompanyMembership.where(company_id: partner_cids).pluck(:user_id))
      end
    end

    clean_uids = recipient_uids.compact.uniq
    clean_uids -= [ author_id ] if author_id.present?
    return User.none if clean_uids.empty?

    User.where(id: clean_uids)
  end

  private

  def normalize_fields
    self.author_name = author_name.to_s.delete("\u0000").strip if author_name
    self.title = title.to_s.delete("\u0000").gsub(/[\r\n]+/, " ").strip if title
    self.body = body.to_s.delete("\u0000").gsub("\r\n", "\n").gsub("\r", "\n").strip if body
    self.audience = audience.to_s.strip.downcase.presence || "team"
    self.category = category.to_s.strip.downcase.presence || "general"
    self.published_at ||= Time.current
  end

  def company_must_be_active
    if company.nil? || company.tombstoned?
      errors.add(:company, "is not active")
    end
  end
end
