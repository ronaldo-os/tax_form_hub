# frozen_string_literal: true

class NetworkRequestsController < ApplicationController
  skip_before_action :custom_auth_redirect, only: [:show, :respond]
  before_action :set_security_headers

  # GET /networks/requests/review?token=...&decision=approve|reject
  # Read-only review screen so email link scanners (SafeLinks, Gmail prefetch) never auto-approve or auto-reject.
  def show
    @token = params[:token].to_s.strip
    @preferred_decision = normalized_decision(params[:decision])
    @network = Network.find_by_valid_approval_token(@token)

    unless @network
      @invalid_reason = "This partner request link has expired, was already responded to, or is invalid."
      render :invalid
      return
    end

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
  # Finalizes Approve or Reject decision after verifying CSRF, single-use token, expiry, and ownership.
  def respond
    @token = params[:token].to_s.strip
    decision = normalized_decision(params[:decision])

    unless decision.present?
      @invalid_reason = "Please choose Approve or Reject to respond to this partner request."
      render :invalid, status: :unprocessable_entity
      return
    end

    @network = Network.find_by_valid_approval_token(@token)
    unless @network
      @invalid_reason = "This partner request link has expired, was already responded to, or is invalid."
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

      if user_signed_in?
        redirect_to networks_path, status: :see_other, notice: "Approved partner request from #{@requester_name}."
      else
        @completed_decision = "approved"
        render :completed
      end
    else
      unless @network.reject!
        @invalid_reason = "This partner request has already been processed."
        render :invalid, status: :unprocessable_entity
        return
      end

      dispatch_decision_notifications(@network, decision: "rejected", url_options: trusted_url_options)

      if user_signed_in?
        redirect_to networks_path, status: :see_other, notice: "Declined partner request from #{@requester_name}."
      else
        @completed_decision = "rejected"
        render :completed
      end
    end
  end

  private

  def set_security_headers
    response.headers["Cache-Control"] = "no-store"
    response.headers["Referrer-Policy"] = "no-referrer"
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
