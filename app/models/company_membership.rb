# frozen_string_literal: true

class CompanyMembership < ApplicationRecord
  ROLES = %w[owner admin editor member].freeze
  ASSIGNABLE_ROLES = %w[admin editor member].freeze
  ADMIN_ASSIGNABLE_ROLES = %w[editor member].freeze

  ROLE_RANK = {
    "member" => 0,
    "editor" => 1,
    "admin" => 2,
    "owner" => 3
  }.freeze

  PERMISSIONS = [
    :view_company_profile,
    :edit_company_info,
    :edit_company_identifiers,
    :manage_team_members,
    :manage_member_roles,
    :manage_admin_roles,
    :manage_announcements,
    :delete_company
  ].freeze

  ROLE_PERMISSIONS = {
    "owner" => [
      :view_company_profile,
      :edit_company_info,
      :edit_company_identifiers,
      :manage_team_members,
      :manage_member_roles,
      :manage_admin_roles,
      :manage_announcements,
      :delete_company
    ].freeze,
    "admin" => [
      :view_company_profile,
      :edit_company_info,
      :edit_company_identifiers,
      :manage_team_members,
      :manage_member_roles,
      :manage_announcements
    ].freeze,
    "editor" => [
      :view_company_profile,
      :edit_company_info
    ].freeze,
    "member" => [
      :view_company_profile
    ].freeze
  }.freeze

  ROLE_METADATA = {
    "owner" => {
      label: "Owner",
      summary: "Full control over company profile, legal & tax IDs, team roles, announcements, and deletion."
    },
    "admin" => {
      label: "Admin",
      summary: "Edit company profile & tax IDs, manage announcements, and invite or update Editor & Member roles."
    },
    "editor" => {
      label: "Editor",
      summary: "Edit company information and logo. Legal & tax identifiers and team settings are read-only."
    },
    "member" => {
      label: "Member",
      summary: "View-only access to the company profile, legal & tax identifiers, and team roster."
    }
  }.freeze

  belongs_to :company
  belongs_to :user
  belongs_to :invited_by, class_name: "User", optional: true

  before_validation :set_defaults

  validates :role, inclusion: { in: ROLES }
  validates :joined_at, presence: true
  validates :user_id, uniqueness: { scope: :company_id, message: "is already a member of this company" }

  scope :ordered_for_roster, -> {
    order(Arel.sql("CASE company_memberships.role WHEN 'owner' THEN 0 WHEN 'admin' THEN 1 WHEN 'editor' THEN 2 ELSE 3 END, company_memberships.joined_at ASC, company_memberships.id ASC"))
  }

  def self.permissions_for_role(role_name)
    ROLE_PERMISSIONS.fetch(role_name.to_s, [].freeze)
  end

  def self.role_has_permission?(role_name, permission)
    permissions_for_role(role_name).include?(permission.to_sym)
  end

  def self.role_label_for(role_name)
    ROLE_METADATA.dig(role_name.to_s, :label) || role_name.to_s.capitalize
  end

  def self.role_summary_for(role_name)
    ROLE_METADATA.dig(role_name.to_s, :summary) || ""
  end

  def self.role_rank(role_name)
    ROLE_RANK.fetch(role_name.to_s, -1)
  end

  def self.role_options_for_select(roles = ASSIGNABLE_ROLES)
    Array(roles).filter_map do |role_name|
      normalized = role_name.to_s
      next unless ASSIGNABLE_ROLES.include?(normalized)

      [ role_label_for(normalized), normalized ]
    end
  end

  def owner?
    role == "owner"
  end

  def admin?
    role == "admin"
  end

  def editor?
    role == "editor"
  end

  def member?
    role == "member"
  end

  def manager?
    owner? || admin?
  end

  def can?(permission)
    self.class.role_has_permission?(role, permission)
  end

  def role_label
    self.class.role_label_for(role)
  end

  def role_summary
    self.class.role_summary_for(role)
  end

  private

  def set_defaults
    self.role = role.to_s.strip.downcase.presence || "member"
    self.joined_at ||= Time.current
  end
end
