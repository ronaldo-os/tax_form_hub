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
    unless current_user.valid_password?(current_password)
      redirect_to edit_profile_path, status: :see_other, alert: "Incorrect password."
      return
    end

    cooldown_key = "account_deletion_cooldown:user:#{current_user.id}"
    hourly_key = "account_deletion_hourly:user:#{current_user.id}"

    if Rails.cache.read(cooldown_key).present?
      redirect_to edit_profile_path, status: :see_other, alert: "Verification email already sent. Wait a minute before retrying."
      return
    end

    hourly_count = Rails.cache.read(hourly_key).to_i
    if hourly_count >= MAX_REQUESTS_PER_HOUR
      redirect_to edit_profile_path, status: :see_other, alert: "Too many requests. Please try again in an hour."
      return
    end

    raw_token = current_user.generate_account_deletion_token!
    expires_at = current_user.account_deletion_expires_at
    valid_for_label = view_context.email_duration_label(User::ACCOUNT_DELETION_TOKEN_TTL)
    confirmation_url = confirm_profile_deletion_url(token: raw_token)

    begin
      AccountMailer.deletion_verification(
        current_user,
        raw_token,
        expires_in: User::ACCOUNT_DELETION_TOKEN_TTL,
        expires_at: expires_at,
        confirmation_url: confirmation_url
      ).deliver_later

      Rails.cache.write(cooldown_key, true, expires_in: REQUEST_COOLDOWN)
      Rails.cache.write(hourly_key, hourly_count + 1, expires_in: 1.hour)

      redirect_to edit_profile_path,
                  status: :see_other,
                  notice: "Verification link sent to #{current_user.email} (valid for #{valid_for_label})."
    rescue StandardError => e
      current_user.clear_account_deletion_token!
      Rails.logger.error "[Users::AccountDeletionsController#create] Failed to send deletion verification email: #{e.class} - #{e.message}"
      redirect_to edit_profile_path, status: :see_other, alert: "Could not send verification email. Please try again."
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

    @expires_at = @target_user.account_deletion_expires_at
    @companies_count = @target_user.companies.count
    @invoices_count = @target_user.invoices.count
    @networks_count = @target_user.networks.count
  end

  # DELETE /profile/deletion/confirm
  # Finalizes permanent deletion after verifying single-use token, expiry, and typed DELETE confirmation.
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

    unless params[:confirmation_text].to_s.strip.upcase == "DELETE"
      @expires_at = @target_user.account_deletion_expires_at
      @companies_count = @target_user.companies.count
      @invoices_count = @target_user.invoices.count
      @networks_count = @target_user.networks.count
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
    rescue StandardError => e
      Rails.logger.error "[Users::AccountDeletionsController#destroy] Failed to delete user #{@target_user.id}: #{e.class} - #{e.message}"
      redirect_to fallback_redirect_path,
                  status: :see_other,
                  alert: "Could not delete account. Please try again."
    end
  end

  private

  def fallback_redirect_path
    user_signed_in? ? edit_profile_path : new_user_session_path
  end
end
