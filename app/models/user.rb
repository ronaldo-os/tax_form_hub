class User < ApplicationRecord
  ACCOUNT_DELETION_TOKEN_TTL = 30.minutes

  # Virtual attribute for sign-up (not stored in DB)
  attr_accessor :company_name

  # Devise modules
  devise :database_authenticatable, :registerable,
         :recoverable, :rememberable, :validatable

  validates :email, format: { 
    with: /\A[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}\z/,
    message: "format is invalid or contains unsupported characters" 
  }

  validates :password, password_complexity: true, if: :password_required?
  # Associations
  belongs_to :company, optional: true
  has_many :companies
  has_many :company_memberships, dependent: :destroy
  has_many :member_companies, through: :company_memberships, source: :company
  has_many :company_announcement_reads, dependent: :destroy
  has_many :networks, dependent: :destroy
  has_many :approved_networks, -> { where(status: "approved") }, class_name: "Network"
  has_many :pending_networks, -> { where(status: "pending") }, class_name: "Network"
  has_many :connected_companies, -> { active }, through: :approved_networks, source: :company
  has_many :recommendations, dependent: :destroy
  has_many :invoices
  has_many :invoice_messages, dependent: :nullify
  has_many :invoice_conversation_participants, dependent: :destroy
  has_many :participated_invoices, through: :invoice_conversation_participants, source: :invoice
  has_many :payments, dependent: :destroy
  has_many :tax_submissions, through: :invoices
  has_many :subscriptions, dependent: :destroy
  has_many :locations, dependent: :destroy
  has_many :notifications, foreign_key: :recipient_id, dependent: :destroy
  has_many :unread_notifications, -> { unread }, class_name: "Notification", foreign_key: :recipient_id
  has_many :activities, dependent: :nullify
  has_one_attached :profile_image
  include ProfileImageValidatable

  # Enums
  enum :role, {
    user: "user",
    superadmin: "superadmin"
  }, suffix: true

  SUPPORTED_CURRENCIES = {
    "PHP" => "Philippine Peso (₱)",
    "USD" => "US Dollar ($)",
    "EUR" => "Euro (€)",
    "GBP" => "British Pound (£)",
    "JPY" => "Japanese Yen (¥)",
    "SGD" => "Singapore Dollar (S$)",
    "CAD" => "Canadian Dollar (C$)",
    "AUD" => "Australian Dollar (A$)"
  }.freeze

  CURRENCY_SYMBOLS = {
    "PHP" => "₱",
    "USD" => "$",
    "EUR" => "€",
    "GBP" => "£",
    "JPY" => "¥",
    "SGD" => "S$",
    "CAD" => "C$",
    "AUD" => "A$"
  }.freeze

  def self.currency_symbol(code)
    CURRENCY_SYMBOLS[code.to_s.upcase] || code.presence || "₱"
  end

  validates :currency, inclusion: { in: SUPPORTED_CURRENCIES.keys }, allow_blank: true

  # Callbacks
  after_initialize :set_defaults, if: :new_record?
  before_save :revoke_account_deletion_token_on_credential_change

  # Methods
  def display_name
    name.presence || email.to_s.split("@").first.tr("._-", " ").titleize
  end

  def accessible_companies
    Company.active.where(user_id: id)
           .or(Company.active.where(id: company_memberships.select(:company_id)))
           .distinct
  end

  def manageable_companies
    managed_ids = company_memberships.where(role: %w[owner admin]).select(:company_id)
    Company.active.where(user_id: id)
           .or(Company.active.where(id: managed_ids))
           .distinct
  end

  def superadmin?
    role == "superadmin"
  end

  def sole_superadmin?
    superadmin? && !User.where(role: "superadmin").where.not(id: id).exists?
  end

  # Memoized count of unread notifications to avoid repeated DB queries per request
  def unread_notifications_count
    @unread_notifications_count ||= unread_notifications.count
  end

  def unread_invoice_messages_count
    @unread_invoice_messages_count ||= unread_notifications.where(action: "invoice_message").count
  end

  def unread_announcements_count
    @unread_announcements_count ||= CompanyAnnouncement.unread_count_for(self)
  end

  def unread_messages_hub_count
    unread_invoice_messages_count + unread_announcements_count
  end

  def reset_unread_notifications_count!
    @unread_notifications_count = nil
    @unread_invoice_messages_count = nil
    @unread_announcements_count = nil
  end

  def reload(options = nil)
    @unread_notifications_count = nil
    @unread_invoice_messages_count = nil
    @unread_announcements_count = nil
    super
  end

  # Account deletion verification token lifecycle (single-use, SHA-256 digested, time-limited)
  def self.digest_account_deletion_token(raw_token)
    Digest::SHA256.hexdigest(raw_token.to_s)
  end

  def self.find_by_valid_account_deletion_token(raw_token)
    token = raw_token.to_s.strip
    return nil if token.blank?

    digest = digest_account_deletion_token(token)
    candidate = find_by(account_deletion_token_digest: digest)
    return nil unless candidate&.account_deletion_token_digest.present?
    return nil unless ActiveSupport::SecurityUtils.secure_compare(candidate.account_deletion_token_digest, digest)
    return nil unless candidate.account_deletion_period_valid?

    candidate
  end

  def generate_account_deletion_token!
    raw_token = SecureRandom.urlsafe_base64(32)
    update_columns(
      account_deletion_token_digest: self.class.digest_account_deletion_token(raw_token),
      account_deletion_sent_at: Time.current,
      updated_at: Time.current
    )
    raw_token
  end

  def clear_account_deletion_token!
    update_columns(
      account_deletion_token_digest: nil,
      account_deletion_sent_at: nil,
      updated_at: Time.current
    )
  end

  def account_deletion_expires_at
    return nil unless account_deletion_sent_at.present?

    account_deletion_sent_at + ACCOUNT_DELETION_TOKEN_TTL
  end

  def account_deletion_period_valid?
    account_deletion_token_digest.present? &&
      account_deletion_expires_at.present? &&
      Time.current <= account_deletion_expires_at
  end

  def account_deletion_pending?
    account_deletion_period_valid?
  end

  # Summarizes blocking active obligations and non-blocking counterparty records
  # that will be preserved & anonymized during account deletion.
  def account_deletion_obligations
    Users::AccountDeletionService.new(self).obligations
  end

  # Permanently removes the user account and private data while tombstoning/anonymizing
  # counterparty references so shared financial and tax records are never wiped.
  def permanently_delete_account!
    Users::AccountDeletionService.new(self).delete!
  end

  private

  def set_defaults
    self.role ||= "user"
    self.currency ||= "PHP"
  end

  def revoke_account_deletion_token_on_credential_change
    return unless persisted?
    return unless account_deletion_token_digest.present? || account_deletion_sent_at.present?
    return unless will_save_change_to_email? || will_save_change_to_encrypted_password?

    self.account_deletion_token_digest = nil
    self.account_deletion_sent_at = nil
  end
end
