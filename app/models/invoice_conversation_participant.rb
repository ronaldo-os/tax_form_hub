# frozen_string_literal: true

class InvoiceConversationParticipant < ApplicationRecord
  SIDES = %w[sender recipient].freeze

  belongs_to :invoice
  belongs_to :user
  belongs_to :company, optional: true
  belongs_to :added_by, class_name: "User", optional: true

  before_validation :normalize_fields

  validates :side, inclusion: { in: SIDES }
  validates :user_id, uniqueness: { scope: :invoice_id, message: "is already in this conversation" }
  validate :company_must_be_active
  validate :participant_must_belong_to_company

  scope :for_side, ->(side_name) { where(side: side_name.to_s) }
  scope :chronological, -> { order(created_at: :asc, id: :asc) }

  def sender_side?
    side == "sender"
  end

  def recipient_side?
    side == "recipient"
  end

  def active_company_member?
    company.present? && !company.tombstoned? && user.present? && company.member?(user)
  end

  private

  def normalize_fields
    self.side = side.to_s.strip.downcase
  end

  def company_must_be_active
    if company.blank? || company.tombstoned?
      errors.add(:company, "must be an active company")
    end
  end

  def participant_must_belong_to_company
    return if company.blank? || user.blank?

    unless company.member?(user)
      errors.add(:user, "must be an existing member of #{company.name.presence || 'your company'}")
    end
  end
end
