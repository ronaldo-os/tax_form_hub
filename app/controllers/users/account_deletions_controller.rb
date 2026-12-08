# frozen_string_literal: true

class Users::AccountDeletionsController < ApplicationController
  skip_before_action :custom_auth_redirect, only: [:show, :destroy]
  before_action :authenticate_user!, only: [:create, :cancel]

  REQUEST_COOLDOWN = 60.seconds
  MAX_REQUESTS_PER_HOUR = 5

  # POST /profile/deletion
  # Re-authenticates the user, enforces rate limits, generates a single-use hashed token
  # with explicit expiry, and emails a verification link.
  def create
    current_password = params[:current_password].to_s
    if current_password.blank?
      respond_create_error(
        html_alert: "Incorrect password.",
        json_error: "Please enter your current password.",
        status: :unprocessable_entity,
        field: "current_password"
      )
      return
    end

    unless current_user.valid_password?(current_password)
      respond_create_error(
        html_alert: "Incorrect password.",
        json_error: "Incorrect password. Please try again.",
        status: :unprocessable_entity,
        field: "current_password"
      )
      return
    end

    obligations = current_user.account_deletion_obligations
    if obligations.blocking?
      respond_create_error(
        html_alert: obligations.blocking_alert_message,
        json_error: obligations.blocking_alert_message,
        status: :unprocessable_entity,
        field: "base"
      )
      return
    end

    cooldown_key = "account_deletion_cooldown:user:#{current_user.id}"
    hourly_key = "account_deletion_hourly:user:#{current_user.id}"

    if Rails.cache.read(cooldown_key).present?
      message = "Verification email already sent. Wait a minute before retrying."
      respond_create_error(
        html_alert: message,
        json_error: message,
        status: :too_many_requests,
        field: "base"
      )
      return
    end

    hourly_count = Rails.cache.read(hourly_key).to_i
    if hourly_count >= MAX_REQUESTS_PER_HOUR
      message = "Too many requests. Please try again in an hour."
      respond_create_error(
        html_alert: message,
        json_error: message,
        status: :too_many_requests,
        field: "base"
      )
      return
    end

    raw_token = current_user.generate_account_deletion_token!
    expires_at = current_user.account_deletion_expires_at
    valid_for_label = view_context.email_duration_label(User::ACCOUNT_DELETION_TOKEN_TTL)
    trusted_url_options = Security::TrustedUrlOptions.for_mailer(request: request)

    begin
      # Deliver synchronously so raw single-use deletion tokens and confirmation URLs
      # are never serialized into ActiveJob logs or Redis/Sidekiq payloads, and so SMTP
      # failures roll back the token cleanly instead of failing silently.
      AccountMailer.deletion_verification(
        current_user,
        raw_token,
        expires_in: User::ACCOUNT_DELETION_TOKEN_TTL,
        expires_at: expires_at,
        url_options: trusted_url_options
      ).deliver_now

      Rails.cache.write(cooldown_key, true, expires_in: REQUEST_COOLDOWN)
      Rails.cache.write(hourly_key, hourly_count + 1, expires_in: 1.hour)

      notice = "Verification link sent to #{current_user.email} (valid for #{valid_for_label})."
      respond_to do |format|
        format.html { redirect_to edit_profile_path, status: :see_other, notice: notice }
        format.json do
          flash[:notice] = notice
          render json: { ok: true, notice: notice, redirect_url: edit_profile_path }, status: :ok
        end
      end
    rescue StandardError => e
      current_user.clear_account_deletion_token!
      Rails.logger.error "[Users::AccountDeletionsController#create] Failed to send deletion verification email: #{e.class}"
      message = "Could not send verification email. Please try again."
      respond_create_error(
        html_alert: message,
        json_error: message,
        status: :service_unavailable,
        field: "base"
      )
    end
  end

  # DELETE /profile/deletion
  # Cancels any pending account deletion request by clearing the stored token digest.
  def cancel
    current_user.clear_account_deletion_token!
    redirect_to edit_profile_path, status: :see_other, notice: "Account deletion request canceled."
  end

  # GET /profile/deletion/confirm?token=...
  # Read-only verification screen (never performs destructive state change on GET).
  def show
    @token = params[:token].to_s.strip
    @target_user = User.find_by_valid_account_deletion_token(@token)

    unless @target_user
      redirect_to fallback_redirect_path,
                  alert: "This deletion link has expired or is invalid."
      return
    end

    if user_signed_in? && current_user.id != @target_user.id
      redirect_to edit_profile_path,
                  alert: "This link belongs to a different account."
      return
    end

    assign_confirmation_view_data(@target_user)
  end

  # DELETE /profile/deletion/confirm
  # Finalizes permanent deletion after verifying single-use token, expiry, active obligations,
  # and typed DELETE confirmation.
  def destroy
    @token = params[:token].to_s.strip
    @target_user = User.find_by_valid_account_deletion_token(@token)

    unless @target_user
      redirect_to fallback_redirect_path,
                  status: :see_other,
                  alert: "This deletion link has expired or is invalid."
      return
    end

    if user_signed_in? && current_user.id != @target_user.id
      redirect_to edit_profile_path,
                  status: :see_other,
                  alert: "This link belongs to a different account."
      return
    end

    assign_confirmation_view_data(@target_user)

    if @obligations.blocking?
      flash.now[:alert] = @obligations.blocking_alert_message
      render :show, status: :unprocessable_entity
      return
    end

    unless params[:confirmation_text].to_s.strip.upcase == "DELETE"
      flash.now[:alert] = "Please type DELETE to confirm."
      render :show, status: :unprocessable_entity
      return
    end

    deleted_email = @target_user.email
    deleted_name = @target_user.display_name

    begin
      @target_user.permanently_delete_account!
      AccountMailer.account_deleted(email: deleted_email, display_name: deleted_name).deliver_later

      # Invalidate active session & authentication cookies completely
      sign_out(@target_user) if user_signed_in?
      reset_session

      redirect_to new_user_session_path,
                  status: :see_other,
                  notice: "Account permanently deleted."
    rescue Users::AccountDeletionService::ActiveObligationsError => e
      @obligations = e.obligations
      flash.now[:alert] = e.message
      render :show, status: :unprocessable_entity
    rescue StandardError => e
      Rails.logger.error "[Users::AccountDeletionsController#destroy] Failed to delete user #{@target_user.id}: #{e.class} - #{e.message}"
      redirect_to fallback_redirect_path,
                  status: :see_other,
                  alert: "Could not delete account. Please try again."
    end
  end

  private

  def respond_create_error(html_alert:, json_error:, status:, field:)
    respond_to do |format|
      format.html { redirect_to edit_profile_path, status: :see_other, alert: html_alert }
      format.json { render json: { ok: false, error: json_error, field: field }, status: status }
    end
  end

  def assign_confirmation_view_data(user)
    @expires_at = user.account_deletion_expires_at
    @companies_count = user.companies.count
    @invoices_count = user.invoices.count
    @networks_count = user.networks.count
    @obligations = user.account_deletion_obligations
  end

  def fallback_redirect_path
    user_signed_in? ? edit_profile_path : new_user_session_path
  end
end
