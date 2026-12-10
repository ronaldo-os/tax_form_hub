# frozen_string_literal: true

class Network < ApplicationRecord
  APPROVAL_TOKEN_TTL = 7.days

  belongs_to :user
  belongs_to :company

  enum :status, {
    pending: "pending",
    approved: "approved",
    rejected: "rejected"
  }

  validates :user_id, uniqueness: { scope: :company_id, message: "has already added this company" }
  validates :status, inclusion: { in: statuses.keys }

  scope :active_pending, -> { pending.where("approval_expires_at IS NULL OR approval_expires_at >= ?", Time.current) }

  def self.digest_approval_token(raw_token)
    Digest::SHA256.hexdigest(raw_token.to_s)
  end

  def self.find_by_valid_approval_token(raw_token)
    token = raw_token.to_s.strip
    return nil if token.blank?

    digest = digest_approval_token(token)
    network = find_by(approval_token_digest: digest)
    return nil unless network&.pending?
    return nil if network.approval_expired?

    network
  end

  def generate_approval_token!
    raw_token = SecureRandom.urlsafe_base64(32)
    now = Time.current
    update!(
      status: "pending",
      approval_token_digest: self.class.digest_approval_token(raw_token),
      approval_sent_at: now,
      approval_expires_at: now + APPROVAL_TOKEN_TTL,
      responded_at: nil
    )
    raw_token
  end

  def clear_approval_token!
    update_columns(
      approval_token_digest: nil,
      updated_at: Time.current
    )
  end

  def approval_expired?
    approval_expires_at.present? && Time.current > approval_expires_at
  end

  def recipient_email
    company&.email_address.presence || company&.user&.email
  end

  def requester_company
    user&.company || user&.companies&.active&.first
  end

  def requester_display_name
    requester_company&.name.presence || user&.display_name || user&.email || "A Tax Form Hub user"
  end

  # Atomically approves a pending partner request, invalidates the single-use token,
  # and establishes the reciprocal connection for the approving company owner when applicable.
  def approve!(reciprocal: true)
    ActiveRecord::Base.transaction do
      lock!
      return false unless pending?

      now = Time.current
      update!(
        status: "approved",
        responded_at: now,
        approval_token_digest: nil
      )

      if reciprocal && company&.user.present? && company.user_id != user_id
        partner_company = requester_company
        if partner_company.present? && !partner_company.tombstoned?
          reverse = company.user.networks.find_or_initialize_by(company: partner_company)
          unless reverse.persisted? && reverse.approved?
            reverse.status = "approved"
            reverse.responded_at = now
            reverse.approval_token_digest = nil
            reverse.save!
          end
        end
      end

      true
    end
  end

  # Atomically declines a pending partner request and invalidates the single-use token.
  def reject!
    ActiveRecord::Base.transaction do
      lock!
      return false unless pending?

      update!(
        status: "rejected",
        responded_at: Time.current,
        approval_token_digest: nil
      )

      true
    end
  end

  # Destroys this network record and, when removing an approved connection,
  # disconnects any reciprocal approved/pending network link(s) held by the
  # partner company's owner to the removing user's companies.
  # Returns an array of removed reciprocal snapshots for symmetric Undo restoration.
  def disconnect_mutually!
    removed_reciprocals = []

    ActiveRecord::Base.transaction do
      was_approved = approved?
      partner_owner = company&.user
      remover_user = user
      remover_company_ids = (remover_user.company_ids + [remover_user.company_id]).compact.uniq

      destroy!

      if was_approved && partner_owner.present? && partner_owner.id != remover_user.id && remover_company_ids.any?
        still_connected_to_owner = remover_user.approved_networks
                                               .joins(:company)
                                               .where(companies: { user_id: partner_owner.id })
                                               .exists?

        unless still_connected_to_owner
          reciprocals = partner_owner.networks
                                     .where(company_id: remover_company_ids, status: %w[approved pending])
                                     .lock
                                     .to_a

          reciprocals.each do |rec|
            removed_reciprocals << {
              "user_id" => rec.user_id,
              "company_id" => rec.company_id,
              "previous_status" => rec.status
            }
            rec.destroy!
          end
        end
      end
    end

    removed_reciprocals
  end
end
