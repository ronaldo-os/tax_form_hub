require "active_support/core_ext/integer/time"

Rails.application.configure do
  # Settings specified here will take precedence over those in config/application.rb.

  # Code is not reloaded between requests.
  config.enable_reloading = false

  # Eager load code on boot. This eager loads most of Rails and
  # your application in memory, allowing both threaded web servers
  # and those relying on copy on write to perform better.
  # Rake tasks automatically ignore this option for performance.
  config.eager_load = true

  # Full error reports are disabled and caching is turned on.
  config.consider_all_requests_local = false
  config.action_controller.perform_caching = true

  # Ensures that a master key has been made available in ENV["RAILS_MASTER_KEY"], config/master.key, or an environment
  # key such as config/credentials/production.key. This key is used to decrypt credentials (and other encrypted files).
  # config.require_master_key = true

  # Disable serving static files from `public/`, relying on NGINX/Apache to do so instead.
  config.public_file_server.headers = {
    "Cache-Control" => "public, s-maxage=31536000, max-age=15552000",
    "Expires" => "#{1.year.from_now.to_formatted_s(:rfc822)}"
  }

  # Compress CSS and JS assets
  config.assets.css_compressor = :sass
  config.assets.js_compressor = :terser

  # Do not fall back to assets pipeline if a precompiled asset is missed.
  config.assets.compile = false

  # Enable serving of images, stylesheets, and JavaScripts from an asset server (CDN)
  # Uncomment and configure with your CDN URL
  # config.asset_host = ENV.fetch("CDN_URL") { "https://cdn.example.com" }

  # Enable gzip and Brotli compression for assets
  config.middleware.use Rack::Deflater

  # Aggressive browser caching for fingerprinted assets
  config.assets.version = '1.0'
  config.assets.digest = true

  # Cache static assets for 1 year (they have fingerprints in the filename)
  config.public_file_server.headers = {
    'Cache-Control' => 'public, max-age=31536000, immutable',
    'Expires' => 1.year.from_now.to_formatted_s(:rfc822)
  }
  
  # Configure Content Security Policy headers for security
  config.content_security_policy do |policy|
    policy.default_src :self, :https
    policy.font_src    :self, :https, :data
    policy.img_src     :self, :https, :data
    policy.object_src  :none
    policy.script_src  :self, :https
    policy.style_src   :self, :https
  end
  
  # Report CSP violations to a specified URI
  # config.content_security_policy_report_uri = "/csp-violation-report-endpoint"

  # Specifies the header that your server uses for sending files.
  # config.action_dispatch.x_sendfile_header = "X-Sendfile" # for Apache
  # config.action_dispatch.x_sendfile_header = "X-Accel-Redirect" # for NGINX

  # Store uploaded files on the local file system (see config/storage.yml for options).
  config.active_storage.service = :minio

  # Mount Action Cable outside main process or domain.
  # config.action_cable.mount_path = nil
  # config.action_cable.url = "wss://example.com/cable"
  # config.action_cable.allowed_request_origins = [ "http://example.com", /http:\/\/example.*/ ]

  # Assume all access to the app is happening through a SSL-terminating reverse proxy.
  # Can be used together with config.force_ssl for Strict-Transport-Security and secure cookies.
  # config.assume_ssl = true

  # Force all access to the app over SSL, use Strict-Transport-Security, and use secure cookies.
  config.force_ssl = true

  # Skip http-to-https redirect for the default health check endpoint.
  # config.ssl_options = { redirect: { exclude: ->(request) { request.path == "/up" } } }

  # Log to STDOUT by default
  config.logger = ActiveSupport::Logger.new(STDOUT)
    .tap  { |logger| logger.formatter = ::Logger::Formatter.new }
    .then { |logger| ActiveSupport::TaggedLogging.new(logger) }

  # Prepend all log lines with the following tags.
  config.log_tags = [ :request_id ]

  # "info" includes generic and useful information about system operation, but avoids logging too much
  # information to avoid inadvertent exposure of personally identifiable information (PII). If you
  # want to log everything, set the level to "debug".
  config.log_level = ENV.fetch("RAILS_LOG_LEVEL", "info")

  config.cache_store = :redis_cache_store, { url: ENV.fetch("REDIS_URL") { "redis://localhost:6379/1" } }

  config.active_job.queue_adapter = :sidekiq
  # config.active_job.queue_name_prefix = "tax_form_hub_production"

  # Disable caching for Action Mailer templates even if Action Controller
  # caching is enabled.
  config.action_mailer.perform_caching = false

  # Raise delivery errors so synchronous security emails (e.g. account deletion verification)
  # can roll back tokens and surface actionable failures instead of failing silently.
  config.action_mailer.raise_delivery_errors = true

  prod_mailer_host = ENV["APP_HOST"].presence || ENV["MAILER_HOST"].presence
  if prod_mailer_host.present?
    prod_url_options = {
      host: prod_mailer_host.strip,
      protocol: ENV.fetch("APP_PROTOCOL", "https")
    }
    prod_port = ENV["APP_PORT"].presence || ENV["MAILER_PORT"].presence
    prod_url_options[:port] = prod_port.to_i if prod_port.present?
    config.action_mailer.default_url_options = prod_url_options
  end

  # Enable locale fallbacks for I18n (makes lookups for any locale fall back to
  # the I18n.default_locale when a translation cannot be found).
  config.i18n.fallbacks = true

  # Don't log any deprecations.
  config.active_support.report_deprecations = false

  # Do not dump schema after migrations.
  config.active_record.dump_schema_after_migration = false

  # Enable DNS rebinding & Host Header Poisoning protection via explicit host allowlist.
  # TODO(security): Always set APP_HOST (and optionally ALLOWED_HOSTS) in production environments.
  prod_allowed_hosts = [ENV["APP_HOST"], ENV["MAILER_HOST"], *ENV["ALLOWED_HOSTS"].to_s.split(",")]
                         .map { |h| h.to_s.strip }
                         .reject(&:blank?)
                         .uniq
  if prod_allowed_hosts.any?
    config.hosts = prod_allowed_hosts
    config.host_authorization = { exclude: ->(request) { request.path == "/up" } }
  end
end
