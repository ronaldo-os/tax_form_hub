# frozen_string_literal: true

# Delivery job for CompanyInvitationMailer that suppresses ActiveJob argument logging
# and blocks enqueueing token-bearing invitation emails into ActiveJob/Redis.
class CompanyInvitationMailerDeliveryJob < ActionMailer::MailDeliveryJob
  self.log_arguments = false

  SYNC_ONLY_ACTIONS = %w[invite_user].freeze

  before_enqueue do |job|
    mailer_action = job.arguments[1].to_s
    if SYNC_ONLY_ACTIONS.include?(mailer_action)
      raise SecurityError,
            "CompanyInvitationMailer.#{mailer_action} must be delivered synchronously via deliver_now " \
            "to prevent leaking raw invitation tokens into ActiveJob logs and Redis."
    end
  end
end
