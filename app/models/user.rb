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
  has_many :networks, dependent: :destroy
  has_many :connected_companies, through: :networks, source: :company
  has_many :recommendations, dependent: :destroy
  has_many :invoices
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

  # Methods
  def display_name
    name.presence || email.to_s.split("@").first.tr("._-", " ").titleize
  end

  def superadmin?
    role == "superadmin"
  end

  # Memoized count of unread notifications to avoid repeated DB queries per request
  def unread_notifications_count
    @unread_notifications_count ||= unread_notifications.count
  end

  def reset_unread_notifications_count!
    @unread_notifications_count = nil
  end

  def reload(options = nil)
    @unread_notifications_count = nil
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

  # Permanently removes the user account and all owned records in strict FK order.
  def permanently_delete_account!
    ActiveRecord::Base.transaction do
      # Invalidate all tokens before removal
      update_columns(
        company_id: nil,
        account_deletion_token_digest: nil,
        account_deletion_sent_at: nil,
        reset_password_token: nil,
        reset_password_sent_at: nil,
        remember_created_at: nil
      )

      owned_company_ids = Company.where(user_id: id).pluck(:id)
      affected_invoice_ids = Invoice.where(user_id: id).pluck(:id)
      if owned_company_ids.any?
        affected_invoice_ids |= Invoice.where(recipient_company_id: owned_company_ids).pluck(:id)
        affected_invoice_ids |= Invoice.where(sale_from_id: owned_company_ids).pluck(:id)
      end

      # Remove rows in legacy credit_notes table using parameterized SQL
      conn = ActiveRecord::Base.connection
      if conn.table_exists?(:credit_notes)
        conn.delete(
          ActiveRecord::Base.sanitize_sql_array([
            "DELETE FROM credit_notes WHERE user_id = ? OR created_by_user_id = ?",
            id, id
          ])
        )
        if affected_invoice_ids.any?
          conn.delete(
            ActiveRecord::Base.sanitize_sql_array([
              "DELETE FROM credit_notes WHERE invoice_id IN (?)",
              affected_invoice_ids
            ])
          )
        end
      end

      # Clear cross-user notification actor references & own notifications
      Notification.where(actor_id: id).update_all(actor_id: nil)
      Notification.where(recipient_id: id).delete_all

      # Clear activity references
      Activity.where(user_id: id).update_all(user_id: nil)
      Activity.where(company_id: owned_company_ids).update_all(company_id: nil) if owned_company_ids.any?
      Activity.where(trackable_type: "Invoice", trackable_id: affected_invoice_ids).delete_all if affected_invoice_ids.any?

      # Destroy tax submissions linked to owned companies or affected invoices (purges attachments)
      tax_submission_ids = []
      tax_submission_ids |= TaxSubmission.where(company_id: owned_company_ids).pluck(:id) if owned_company_ids.any?
      tax_submission_ids |= TaxSubmission.where(invoice_id: affected_invoice_ids).pluck(:id) if affected_invoice_ids.any?
      TaxSubmission.where(id: tax_submission_ids).find_each(&:destroy!) if tax_submission_ids.any?

      # Clear payments before destroying invoices/user
      Payment.where(user_id: id).delete_all
      Payment.where(invoice_id: affected_invoice_ids).delete_all if affected_invoice_ids.any?

      # Break self-referential & subscription FKs on invoices before destroying them
      if affected_invoice_ids.any?
        Invoice.where(credit_note_original_invoice_id: affected_invoice_ids).update_all(credit_note_original_invoice_id: nil)
        Invoice.where(recurring_parent_invoice_id: affected_invoice_ids).update_all(recurring_parent_invoice_id: nil)
        Invoice.where(id: affected_invoice_ids).update_all(
          credit_note_original_invoice_id: nil,
          recurring_parent_invoice_id: nil,
          subscription_id: nil
        )
        Invoice.where(id: affected_invoice_ids).find_each(&:destroy!)
      end

      # Destroy subscriptions owned by user or tied to owned companies
      subscription_ids = Subscription.where(user_id: id).pluck(:id)
      if owned_company_ids.any?
        subscription_ids |= Subscription.where(recipient_company_id: owned_company_ids).pluck(:id)
        subscription_ids |= Subscription.where(sale_from_company_id: owned_company_ids).pluck(:id)
      end
      if subscription_ids.any?
        Invoice.where(subscription_id: subscription_ids).update_all(subscription_id: nil)
        Subscription.where(id: subscription_ids).delete_all
      end

      # Remove owned companies and company-scoped records
      if owned_company_ids.any?
        User.where(company_id: owned_company_ids).update_all(company_id: nil)
        TaxRate.where(company_id: owned_company_ids).delete_all
        Unit.where(company_id: owned_company_ids).delete_all
        Network.where(company_id: owned_company_ids).delete_all
        Recommendation.where(company_id: owned_company_ids).delete_all
        Company.where(id: owned_company_ids).find_each(&:destroy!)
      end

      # Remove remaining user-owned records
      Network.where(user_id: id).delete_all
      Recommendation.where(user_id: id).delete_all
      Location.where(user_id: id).find_each(&:destroy!)

      profile_image.purge if profile_image.attached?
      destroy!
    end
  end

  private

  def set_defaults
    self.role ||= "user"
    self.currency ||= "PHP"
  end
end
