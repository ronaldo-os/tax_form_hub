# frozen_string_literal: true

# Delivery job for AccountMailer that:
# 1. Suppresses ActiveJob argument logging to prevent PII leakage in server logs.
# 2. Explicitly blocks enqueueing token-bearing actions (deletion_verification) into
#    ActiveJob/Redis so raw single-use deletion tokens are only ever delivered synchronously.
class AccountMailerDeliveryJob < ActionMailer::MailDeliveryJob
  self.log_arguments = false

  SYNC_ONLY_ACTIONS = %w[deletion_verification].freeze

  before_enqueue do |job|
    mailer_action = job.arguments[1].to_s
    if SYNC_ONLY_ACTIONS.include?(mailer_action)
      raise SecurityError,
            "AccountMailer.#{mailer_action} must be delivered synchronously via deliver_now " \
            "to prevent leaking raw verification tokens into ActiveJob logs and Redis."
    end
  end
end
