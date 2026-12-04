# frozen_string_literal: true

class AccountMailer < ApplicationMailer
  def deletion_verification(user, raw_token, expires_in: User::ACCOUNT_DELETION_TOKEN_TTL, expires_at: nil, confirmation_url: nil)
    @user = user
    @raw_token = raw_token
    @expires_in = expires_in.presence || User::ACCOUNT_DELETION_TOKEN_TTL
    @expires_at = expires_at.presence || @user.account_deletion_expires_at || (@expires_in.respond_to?(:from_now) ? @expires_in.from_now : Time.current + @expires_in.to_i)
    @confirmation_url = safe_confirmation_url(confirmation_url) || confirm_profile_deletion_url(token: @raw_token)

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

  def safe_confirmation_url(url)
    candidate = url.to_s.strip
    return nil if candidate.blank?

    uri = URI.parse(candidate)
    return nil unless %w[http https].include?(uri.scheme) && uri.host.present?

    candidate
  rescue URI::InvalidURIError
    nil
  end
end
