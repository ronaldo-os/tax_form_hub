# frozen_string_literal: true

class AccountMailer < ApplicationMailer
  def deletion_verification(user, raw_token, expires_in: User::ACCOUNT_DELETION_TOKEN_TTL, expires_at: nil)
    @user = user
    @raw_token = raw_token
    @expires_in = expires_in.presence || User::ACCOUNT_DELETION_TOKEN_TTL
    @expires_at = expires_at.presence || @user.account_deletion_expires_at || (@expires_in.respond_to?(:from_now) ? @expires_in.from_now : Time.current + @expires_in.to_i)
    @confirmation_url = confirm_profile_deletion_url(token: @raw_token)

    mail(
      to: @user.email,
      subject: "Verify account deletion for Tax Form Hub"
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
end
