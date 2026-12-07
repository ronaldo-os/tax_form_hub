# frozen_string_literal: true

require "ipaddr"
require "uri"

module Security
  # Centralizes canonical host/origin resolution and strict host allowlisting
  # for outbound security emails (preventing Host Header Poisoning and open redirects).
  module TrustedUrlOptions
    PRIVATE_DEV_SUBNETS = [
      IPAddr.new("127.0.0.0/8"),
      IPAddr.new("::1/128"),
      IPAddr.new("10.0.0.0/8"),
      IPAddr.new("172.16.0.0/12"),
      IPAddr.new("192.168.0.0/16")
    ].freeze

    VALID_HOSTNAME_REGEX = /\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*\z/i
    ALLOWED_SCHEMES = %w[http https].freeze

    module_function

    # Returns canonical URL options derived strictly from environment variables
    # or Rails ActionMailer default_url_options (never from untrusted request headers).
    def canonical_options
      env_host = configured_env_host
      if env_host.present?
        opts = {
          host: env_host,
          protocol: configured_protocol
        }
        port = configured_env_port
        opts[:port] = port if port.present? && !default_port?(opts[:protocol], port)
        return opts
      end

      defaults = (Rails.application.config.action_mailer.default_url_options || {}).symbolize_keys
      host = normalize_host(defaults[:host])
      protocol = normalize_protocol(defaults[:protocol]) || default_protocol

      opts = { protocol: protocol }
      opts[:host] = host if host.present?
      port = normalize_port(defaults[:port])
      opts[:port] = port if port.present? && !default_port?(protocol, port)
      opts
    end

    # Resolves URL options for outbound mailer links.
    # - When APP_HOST / MAILER_HOST is explicitly configured, ALWAYS uses that canonical
    #   origin regardless of incoming Host or X-Forwarded-Host headers.
    # - Otherwise (e.g. local LAN/WSL2 dev or test), accepts request host/port ONLY if
    #   the host passes strict allowlist validation; untrusted hosts fall back to canonical_options.
    def for_mailer(request: nil)
      return canonical_options if configured_env_host.present?
      return canonical_options if request.nil? || Rails.env.production?

      req_host = normalize_host(request.host)
      unless trusted_host?(req_host)
        Rails.logger.warn("[Security::TrustedUrlOptions] Rejected untrusted request host for mailer URL; using canonical default.")
        return canonical_options
      end

      req_protocol = normalize_protocol(request.protocol) || default_protocol
      req_port = normalize_port(request.port)

      opts = {
        protocol: req_protocol,
        host: req_host
      }
      opts[:port] = req_port if req_port.present? && !default_port?(req_protocol, req_port)
      opts
    end

    # Validates a prebuilt URL against allowed schemes (http/https), absence of
    # userinfo (@-injection), and strict host allowlisting.
    def sanitize_url(url)
      candidate = url.to_s.strip
      return nil if candidate.blank? || candidate.match?(/[\r\n]/)

      uri = URI.parse(candidate)
      return nil unless ALLOWED_SCHEMES.include?(uri.scheme)
      return nil if uri.userinfo.present?
      return nil unless trusted_host?(uri.host)

      candidate
    rescue URI::InvalidURIError
      nil
    end

    # Validates whether a hostname or IP address is explicitly allowlisted for this environment.
    def trusted_host?(raw_host)
      host = normalize_host(raw_host)
      return false if host.blank?

      return true if explicitly_allowed_hosts.include?(host)

      if Rails.env.development? || Rails.env.test?
        return true if %w[localhost 127.0.0.1 ::1].include?(host)
        return true if private_dev_ip?(host)
      end

      if Rails.env.test?
        return true if %w[example.com www.example.com].include?(host)
      end

      false
    end

    # Returns host entries suitable for Rails `config.hosts` in development.
    def development_allowed_hosts
      hosts = ["localhost", "127.0.0.1", "::1", *PRIVATE_DEV_SUBNETS]
      hosts.concat(explicitly_allowed_hosts)
      hosts.uniq
    end

    # Returns explicitly configured allowed hosts from ENV (APP_HOST, MAILER_HOST, ALLOWED_HOSTS)
    # plus configured ActionMailer default_url_options[:host].
    def explicitly_allowed_hosts
      raw_entries = []
      raw_entries << ENV["APP_HOST"]
      raw_entries << ENV["MAILER_HOST"]
      raw_entries.concat(ENV["ALLOWED_HOSTS"].to_s.split(","))
      raw_entries << Rails.application.config.action_mailer.default_url_options&.dig(:host)
      raw_entries << Rails.application.config.action_mailer.default_url_options&.dig("host")

      raw_entries.filter_map { |entry| normalize_host(entry) }.uniq
    end

    def configured_env_host
      normalize_host(ENV["APP_HOST"].presence || ENV["MAILER_HOST"].presence)
    end

    def configured_env_port
      normalize_port(ENV["APP_PORT"].presence || ENV["MAILER_PORT"].presence)
    end

    def configured_protocol
      normalize_protocol(ENV["APP_PROTOCOL"].presence || ENV["MAILER_PROTOCOL"].presence) || default_protocol
    end

    def default_protocol
      Rails.env.production? ? "https" : "http"
    end

    def normalize_host(raw_host)
      host = raw_host.to_s.strip.downcase
      return nil if host.blank?
      # Reject schemes, paths, ports, userinfo, whitespace, or control chars
      return nil if host.match?(/[\s\/@\\\r\n]/)

      # Strip brackets around IPv6 literal if present
      unbracketed = host.start_with?("[") && host.end_with?("]") ? host[1..-2] : host

      # Check IP literal first (IPv4 or IPv6)
      begin
        IPAddr.new(unbracketed)
        return unbracketed
      rescue IPAddr::InvalidAddressError
        # Not an IP literal; validate as DNS hostname without port
      end

      return nil if host.include?(":")
      return nil unless host.match?(VALID_HOSTNAME_REGEX)

      host
    end

    def normalize_protocol(raw_protocol)
      proto = raw_protocol.to_s.strip.downcase.delete_suffix("://").delete_suffix(":")
      ALLOWED_SCHEMES.include?(proto) ? proto : nil
    end

    def normalize_port(raw_port)
      return nil if raw_port.blank?

      port = Integer(raw_port.to_s.strip, 10)
      (1..65_535).cover?(port) ? port : nil
    rescue ArgumentError, TypeError
      nil
    end

    def default_port?(protocol, port)
      (protocol == "http" && port == 80) || (protocol == "https" && port == 443)
    end

    def private_dev_ip?(host)
      ip = IPAddr.new(host)
      PRIVATE_DEV_SUBNETS.any? { |subnet| subnet.include?(ip) }
    rescue IPAddr::InvalidAddressError
      false
    end
  end
end
