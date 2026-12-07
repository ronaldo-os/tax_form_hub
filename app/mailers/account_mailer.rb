# frozen_string_literal: true

class AccountMailer < ApplicationMailer
  self.delivery_job = AccountMailerDeliveryJob

  def deletion_verification(user, raw_token, expires_in: User::ACCOUNT_DELETION_TOKEN_TTL, expires_at: nil, url_options: nil, confirmation_url: nil)
    @user = user
    @raw_token = raw_token
    @expires_in = expires_in.presence || User::ACCOUNT_DELETION_TOKEN_TTL
    @expires_at = expires_at.presence || @user.account_deletion_expires_at || (@expires_in.respond_to?(:from_now) ? @expires_in.from_now : Time.current + @expires_in.to_i)
    @confirmation_url = build_safe_confirmation_url(raw_token: @raw_token, url_options: url_options, confirmation_url: confirmation_url)

    mail(
      to: @user.email,
      subject: "Action required: Confirm permanent deletion of your Tax Form Hub account"
    )
  end

  def account_deleted(email:, display_name: nil)
    @email = email
    @display_name = display_name.presence || email.to_s.split("@").first

    mail(
      to: @email,
      subject: "Your Tax Form Hub account has been deleted"
    )
  end

  private

  def build_safe_confirmation_url(raw_token:, url_options:, confirmation_url:)
    if confirmation_url.present?
      sanitized = Security::TrustedUrlOptions.sanitize_url(confirmation_url)
      return sanitized if sanitized.present?
    end

    resolved_options = resolve_safe_url_options(url_options)
    confirm_profile_deletion_url(token: raw_token, **resolved_options)
  end

  def resolve_safe_url_options(raw_options)
    return Security::TrustedUrlOptions.canonical_options unless raw_options.is_a?(Hash)
    return Security::TrustedUrlOptions.canonical_options if Security::TrustedUrlOptions.configured_env_host.present?

    symbolized = raw_options.symbolize_keys
    host = Security::TrustedUrlOptions.normalize_host(symbolized[:host])
    return Security::TrustedUrlOptions.canonical_options unless Security::TrustedUrlOptions.trusted_host?(host)

    protocol = Security::TrustedUrlOptions.normalize_protocol(symbolized[:protocol]) || Security::TrustedUrlOptions.default_protocol
    port = Security::TrustedUrlOptions.normalize_port(symbolized[:port])

    opts = { protocol: protocol, host: host }
    opts[:port] = port if port.present? && !Security::TrustedUrlOptions.default_port?(protocol, port)
    opts
  end
end
