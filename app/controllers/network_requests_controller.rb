# frozen_string_literal: true

class NetworkRequestsController < ApplicationController
  skip_before_action :custom_auth_redirect, only: [:show, :respond]
  before_action :set_security_headers
  before_action :load_request_params
  before_action :ensure_valid_pending_request
  before_action :require_login_for_partner_request!

  # GET /networks/requests/review?token=...&decision=approve|reject
  # Read-only review screen so email link scanners (SafeLinks, Gmail prefetch) never auto-approve or auto-reject.
  def show
    if wrong_signed_in_account?(@network)
      redirect_to networks_path, alert: "This partner request belongs to a different company account."
      return
    end

    @company = @network.company
    @requester_company = @network.requester_company
    @requester_name = @network.requester_display_name
    @expires_at = @network.approval_expires_at
  end

  # POST /networks/requests/respond
  # Finalizes Approve or Reject decision after verifying authentication, CSRF, single-use token, expiry, and ownership.
  def respond
    decision = @preferred_decision

    unless decision.present?
      @invalid_reason = "Please choose Approve or Reject to respond to this partner request."
      render :invalid, status: :unprocessable_entity
      return
    end

    if wrong_signed_in_account?(@network)
      redirect_to networks_path, status: :see_other, alert: "You are not authorized to respond to this partner request."
      return
    end

    @company = @network.company
    @requester_name = @network.requester_display_name
    trusted_url_options = Security::TrustedUrlOptions.for_mailer(request: request)

    if decision == "approve"
      unless @network.approve!(reciprocal: true)
        @invalid_reason = "This partner request has already been processed."
        render :invalid, status: :unprocessable_entity
        return
      end

      dispatch_decision_notifications(@network, decision: "approved", url_options: trusted_url_options)
      redirect_to networks_path, status: :see_other, notice: "Approved partner request from #{@requester_name}."
    else
      unless @network.reject!
        @invalid_reason = "This partner request has already been processed."
        render :invalid, status: :unprocessable_entity
        return
      end

      dispatch_decision_notifications(@network, decision: "rejected", url_options: trusted_url_options)
      redirect_to networks_path, status: :see_other, notice: "Declined partner request from #{@requester_name}."
    end
  end

  private

  # Use `same-origin` rather than `no-referrer`: strips `?token=` from all cross-origin Referer
  # headers while letting browsers send the real same-origin `Origin` header on POST so Rails
  # `forgery_protection_origin_check` does not fail with `Origin: null` (422 InvalidAuthenticityToken).
  def set_security_headers
    response.headers["Cache-Control"] = "no-store"
    response.headers["Referrer-Policy"] = "same-origin"
  end

  def load_request_params
    @token = params[:token].to_s.strip
    @preferred_decision = normalized_decision(params[:decision])
  end

  def ensure_valid_pending_request
    @network = Network.find_by_valid_approval_token(@token)
    return if @network.present?

    @invalid_reason = "This partner request link has expired, was already responded to, or is invalid."
    status = request.post? ? :unprocessable_entity : :ok
    render :invalid, status: status
  end

  def require_login_for_partner_request!
    return if user_signed_in?

    return_params = { token: @token }
    return_params[:decision] = @preferred_decision if @preferred_decision.present?
    store_location_for(:user, review_network_request_path(return_params))

    if request.post?
      redirect_to new_user_session_path,
                  status: :see_other,
                  alert: "Your session expired. Please sign in to confirm this partner connection request."
    else
      redirect_to new_user_session_path,
                  notice: "Please sign in to review and confirm this partner connection request."
    end
  end

  def normalized_decision(raw)
    val = raw.to_s.strip.downcase
    %w[approve reject].include?(val) ? val : nil
  end

  def wrong_signed_in_account?(network)
    return false unless user_signed_in?

    owner_id = network.company&.user_id
    owner_id.present? && current_user.id != owner_id
  end

  def dispatch_decision_notifications(network, decision:, url_options:)
    NotificationService.notify_network_request_decision(network, decision: decision)
    NetworkConnectionMailer.partner_request_decision(
      network,
      decision: decision,
      url_options: url_options
    ).deliver_later
  rescue StandardError => e
    Rails.logger.error "[NetworkRequestsController] Failed to dispatch decision notifications: #{e.class}"
  end
end
