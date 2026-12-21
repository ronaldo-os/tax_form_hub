# frozen_string_literal: true

require "digest"

class CompanyInvitation < ApplicationRecord
  INVITATION_TTL = 7.days
  INVITABLE_ROLES = CompanyMembership::ASSIGNABLE_ROLES
  STATUSES = %w[pending accepted declined revoked expired].freeze
  EMAIL_REGEX = /\A[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}\z/

  belongs_to :company
  belongs_to :invited_by, class_name: "User", optional: true
  belongs_to :accepted_by, class_name: "User", optional: true

  before_validation :normalize_fields

  validates :email,
            presence: { message: "is required" },
            length: { maximum: 254 },
            format: { with: EMAIL_REGEX, message: "format is invalid" }
  validates :role, inclusion: { in: INVITABLE_ROLES }
  validates :status, inclusion: { in: STATUSES }
  validates :expires_at, presence: true
  validate :company_must_be_active, on: :create
  validate :invitee_not_already_member, on: :create
  validate :no_duplicate_active_pending_invitation, on: :create

  scope :pending_status, -> { where(status: "pending") }
  scope :pending_active, -> { where(status: "pending").where("expires_at > ?", Time.current) }
  scope :pending_for_email, ->(addr) { pending_active.where(email: addr.to_s.strip.downcase) }

  def self.digest_token(raw_token)
    Digest::SHA256.hexdigest(raw_token.to_s)
  end

  def self.find_by_valid_token(raw_token)
    token = raw_token.to_s.strip
    return nil if token.blank?

    digest = digest_token(token)
    candidate = includes(:company, :invited_by).find_by(token_digest: digest, status: "pending")
    return nil unless candidate&.token_digest.present?
    return nil unless ActiveSupport::SecurityUtils.secure_compare(candidate.token_digest, digest)
    return nil if candidate.expired?
    return nil if candidate.company.nil? || candidate.company.tombstoned?

    candidate
  end

  def self.expire_stale_pending!(company_id:, email:)
    normalized = email.to_s.strip.downcase
    return if company_id.blank? || normalized.blank?

    where(company_id: company_id, email: normalized, status: "pending")
      .where("expires_at <= ?", Time.current)
      .update_all(status: "expired", token_digest: nil, updated_at: Time.current)
  end

  def generate_token!
    raw_token = SecureRandom.urlsafe_base64(32)
    now = Time.current
    update_columns(
      token_digest: self.class.digest_token(raw_token),
      status: "pending",
      sent_at: now,
      expires_at: now + INVITATION_TTL,
      responded_at: nil,
      updated_at: now
    )
    raw_token
  end

  def expired?
    expires_at.blank? || Time.current > expires_at
  end

  def pending_active?
    status == "pending" && !expired?
  end

  def email_matches?(user)
    user.present? && user.email.to_s.strip.downcase == email.to_s.strip.downcase
  end

  def inviter_display_name
    invited_by&.display_name.presence || invited_by&.email.presence || "A team member"
  end

  def role_label
    CompanyMembership.role_label_for(role)
  end

  def role_summary
    CompanyMembership.role_summary_for(role)
  end

  def accept_for!(user)
    return nil unless user&.persisted?

    membership = nil
    ActiveRecord::Base.transaction do
      lock!
      return nil unless pending_active?
      return nil unless email_matches?(user)
      return nil if company.nil? || company.tombstoned?

      membership = company.company_memberships.find_by(user_id: user.id)
      if membership.nil?
        membership = company.company_memberships.create!(
          user: user,
          role: role,
          invited_by: invited_by,
          joined_at: Time.current
        )
      elsif !membership.owner? && CompanyMembership.role_rank(role) > CompanyMembership.role_rank(membership.role)
        membership.update!(role: role)
      end

      if user.company_id.blank?
        user.update_column(:company_id, company.id)
      end

      now = Time.current
      update_columns(
        status: "accepted",
        accepted_by_id: user.id,
        responded_at: now,
        token_digest: nil,
        updated_at: now
      )
    end
    membership
  end

  def decline_by!(user = nil)
    ActiveRecord::Base.transaction do
      lock!
      return false unless pending_active?
      return false if user.present? && !email_matches?(user)

      now = Time.current
      update_columns(
        status: "declined",
        responded_at: now,
        token_digest: nil,
        updated_at: now
      )
      true
    end
  end

  def revoke!
    ActiveRecord::Base.transaction do
      lock!
      return false unless status == "pending"

      now = Time.current
      update_columns(
        status: "revoked",
        responded_at: now,
        token_digest: nil,
        updated_at: now
      )
      true
    end
  end

  private

  def normalize_fields
    self.email = email.to_s.delete("\u0000").strip.downcase
    self.role = role.to_s.strip.downcase.presence || "member"
    self.status = status.to_s.strip.downcase.presence || "pending"
    self.expires_at ||= INVITATION_TTL.from_now
  end

  def company_must_be_active
    if company.nil? || company.tombstoned?
      errors.add(:company, "is not active")
    end
  end

  def invitee_not_already_member
    return if company.blank? || email.blank?

    existing_user = User.where("LOWER(email) = ?", email).first
    return unless existing_user

    if company.member?(existing_user)
      errors.add(:email, "is already a member of #{company.name.presence || 'this company'}")
    end
  end

  def no_duplicate_active_pending_invitation
    return if company_id.blank? || email.blank? || status != "pending"

    if self.class.pending_active.where(company_id: company_id, email: email).where.not(id: id).exists?
      errors.add(:email, "already has a pending invitation for #{company&.name.presence || 'this company'}")
    end
  end
end
