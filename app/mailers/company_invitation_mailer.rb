# frozen_string_literal: true

class CompanyInvitationMailer < ApplicationMailer
  self.delivery_job = CompanyInvitationMailerDeliveryJob

  def invite_user(invitation, raw_token, url_options: nil)
    @invitation = invitation
    @company = invitation.company
    @inviter_name = invitation.inviter_display_name
    @inviter_email = invitation.invited_by&.email
    @recipient_email = invitation.email
    @role_label = invitation.role_label
    @expires_in = CompanyInvitation::INVITATION_TTL
    @expires_at = invitation.expires_at || @expires_in.from_now

    resolved_options = resolve_safe_url_options(url_options)
    @review_url = review_company_invitation_url(token: raw_token, **resolved_options)

    safe_company = sanitize_subject_fragment(@company&.name || "a company", 80)

    mail(
      to: @recipient_email,
      subject: "You're invited to join #{safe_company} on Tax Form Hub"
    )
  end

  private

  def sanitize_subject_fragment(value, max_length)
    value.to_s.gsub(/[\r\n]+/, " ").strip.truncate(max_length)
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
