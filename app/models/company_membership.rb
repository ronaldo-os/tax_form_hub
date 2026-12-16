# frozen_string_literal: true

class CompanyMembership < ApplicationRecord
  ROLES = %w[owner admin member].freeze
  ASSIGNABLE_ROLES = %w[admin member].freeze

  belongs_to :company
  belongs_to :user
  belongs_to :invited_by, class_name: "User", optional: true

  before_validation :set_defaults

  validates :role, inclusion: { in: ROLES }
  validates :joined_at, presence: true
  validates :user_id, uniqueness: { scope: :company_id, message: "is already a member of this company" }

  scope :ordered_for_roster, -> {
    order(Arel.sql("CASE company_memberships.role WHEN 'owner' THEN 0 WHEN 'admin' THEN 1 ELSE 2 END, company_memberships.joined_at ASC, company_memberships.id ASC"))
  }

  def owner?
    role == "owner"
  end

  def admin?
    role == "admin"
  end

  def member?
    role == "member"
  end

  def manager?
    owner? || admin?
  end

  def role_label
    role.to_s.capitalize
  end

  private

  def set_defaults
    self.role = "member" if role.blank?
    self.joined_at ||= Time.current
  end
end
