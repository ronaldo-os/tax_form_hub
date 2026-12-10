# frozen_string_literal: true

class NetworkConnectionMailer < ApplicationMailer
  self.delivery_job = NetworkConnectionMailerDeliveryJob

  def partner_request(network, raw_token, url_options: nil)
    @network = network
    @company = network.company
    @requester = network.user
    @requester_company = network.requester_company
    @requester_name = network.requester_display_name
    @recipient_email = network.recipient_email
    @expires_in = Network::APPROVAL_TOKEN_TTL
    @expires_at = network.approval_expires_at || @expires_in.from_now

    resolved_options = resolve_safe_url_options(url_options)
    @approve_url = review_network_request_url(token: raw_token, decision: "approve", **resolved_options)
    @reject_url = review_network_request_url(token: raw_token, decision: "reject", **resolved_options)
    @review_url = review_network_request_url(token: raw_token, **resolved_options)

    safe_requester = sanitize_subject_fragment(@requester_name, 80)
    safe_company = sanitize_subject_fragment(@company&.name || "your company", 80)

    mail(
      to: @recipient_email,
      subject: "Partner request: #{safe_requester} wants to connect with #{safe_company} on Tax Form Hub"
    )
  end

  def partner_request_decision(network, decision:, url_options: nil)
    @network = network
    @company = network.company
    @requester = network.user
    @decision = decision.to_s == "approved" ? "approved" : "rejected"
    @approved = (@decision == "approved")
    @responded_at = network.responded_at || Time.current

    resolved_options = resolve_safe_url_options(url_options)
    @networks_url = networks_url(**resolved_options)

    safe_company = sanitize_subject_fragment(@company&.name || "A company", 80)
    subject = if @approved
                "#{safe_company} approved your partner request on Tax Form Hub"
              else
                "#{safe_company} declined your partner request on Tax Form Hub"
              end

    mail(
      to: @requester.email,
      subject: subject
    )
  end

  def partner_removed(company:, remover:, removed_at: nil, url_options: nil)
    @company = company
    @company_name = company&.name || "your company"
    @remover = remover
    remover_company = remover&.company || remover&.companies&.active&.first
    @remover_name = remover_company&.name.presence || remover&.display_name || remover&.email || "A partner"
    @removed_at = removed_at.presence || Time.current

    recipients = [company&.user&.email, company&.email_address]
                   .compact
                   .map { |addr| addr.to_s.strip.downcase }
                   .reject(&:blank?)
                   .uniq
    return if recipients.empty?

    resolved_options = resolve_safe_url_options(url_options)
    @networks_url = networks_url(**resolved_options)

    safe_remover = sanitize_subject_fragment(@remover_name, 80)
    safe_company = sanitize_subject_fragment(@company_name, 80)

    mail(
      to: recipients,
      subject: "#{safe_remover} removed #{safe_company} from their network on Tax Form Hub"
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
