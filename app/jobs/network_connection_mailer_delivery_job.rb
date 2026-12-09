# frozen_string_literal: true

# Delivery job for NetworkConnectionMailer that suppresses ActiveJob argument logging
# and blocks enqueueing token-bearing partner_request emails into ActiveJob/Redis.
class NetworkConnectionMailerDeliveryJob < ActionMailer::MailDeliveryJob
  self.log_arguments = false

  SYNC_ONLY_ACTIONS = %w[partner_request].freeze

  before_enqueue do |job|
    mailer_action = job.arguments[1].to_s
    if SYNC_ONLY_ACTIONS.include?(mailer_action)
      raise SecurityError,
            "NetworkConnectionMailer.#{mailer_action} must be delivered synchronously via deliver_now " \
            "to prevent leaking raw approval tokens into ActiveJob logs and Redis."
    end
  end
end
