# frozen_string_literal: true

class CompanyInvitationsController < ApplicationController
  MAX_INVITATIONS_PER_HOUR = 25

  skip_before_action :custom_auth_redirect, only: [:review, :respond]
  before_action :set_security_headers, only: [:review, :respond]
  before_action :set_company_and_authorize_manager!, only: [:create, :resend, :destroy]
  before_action :enforce_invitation_rate_limit!, only: [:create, :resend]

  # POST /companies/:company_id/invitations
  def create
    email = invitation_params[:email].to_s.strip.downcase
    role = invitation_params[:role].to_s.strip.downcase.presence || "member"

    unless CompanyInvitation::INVITABLE_ROLES.include?(role)
      redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                  status: :see_other,
                  alert: "Invalid role selected."
      return
    end

    unless @company.assignable_roles_for(current_user).include?(role)
      redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                  status: :see_other,
                  alert: "Not authorized. Only the company owner can invite users as Admin."
      return
    end

    CompanyInvitation.expire_stale_pending!(company_id: @company.id, email: email)

    @invitation = @company.company_invitations.build(
      email: email,
      role: role,
      invited_by: current_user
    )

    if @invitation.save
      raw_token = @invitation.generate_token!
      deliver_invitation_email!(@invitation, raw_token)
      NotificationService.notify_company_invitation_received(@invitation)

      redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                  status: :see_other,
                  notice: "Invitation sent to #{@invitation.email} as #{@invitation.role_label}."
    else
      redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                  status: :see_other,
                  alert: @invitation.errors.full_messages.first || "Unable to send invitation."
    end
  end

  # POST /companies/:company_id/invitations/:id/resend
  def resend
    @invitation = @company.company_invitations.find_by(id: params[:id])
    unless @invitation&.status == "pending"
      redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                  status: :see_other,
                  alert: "This invitation is no longer pending."
      return
    end

    unless @company.can_manage_invitation?(current_user, @invitation)
      redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                  status: :see_other,
                  alert: "Not authorized. Only the company owner can manage Admin invitations."
      return
    end

    raw_token = @invitation.generate_token!
    deliver_invitation_email!(@invitation, raw_token)
    NotificationService.notify_company_invitation_received(@invitation)

    redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                status: :see_other,
                notice: "Invitation resent to #{@invitation.email}."
  end

  # DELETE /companies/:company_id/invitations/:id
  def destroy
    @invitation = @company.company_invitations.find_by(id: params[:id])
    unless @invitation
      redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                  status: :see_other,
                  alert: "Invitation could not be revoked or was already processed."
      return
    end

    unless @company.can_manage_invitation?(current_user, @invitation)
      redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                  status: :see_other,
                  alert: "Not authorized. Only the company owner can manage Admin invitations."
      return
    end

    unless @invitation.revoke!
      redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                  status: :see_other,
                  alert: "Invitation could not be revoked or was already processed."
      return
    end

    redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                status: :see_other,
                notice: "Revoked invitation for #{@invitation.email}."
  end

  # GET /company_invitations/review?token=...
  # Read-only confirmation screen so email prefetchers/link scanners never auto-accept.
  def review
    @token = params[:token].to_s.strip
    @invitation = CompanyInvitation.find_by_valid_token(@token)

    unless @invitation
      @invalid_reason = "This invitation link has expired, was revoked, or has already been used."
      render :invalid, status: :ok
      return
    end

    @company = @invitation.company
    @inviter_name = @invitation.inviter_display_name
    @expires_at = @invitation.expires_at

    if user_signed_in?
      @email_matches = @invitation.email_matches?(current_user)
    else
      store_location_for(:user, review_company_invitation_path(token: @token))
    end
  end

  # POST /company_invitations/respond
  def respond
    decision = params[:decision].to_s.strip.downcase
    unless %w[accept decline].include?(decision)
      @invalid_reason = "Please choose Accept or Decline to respond to this invitation."
      render :invalid, status: :unprocessable_entity
      return
    end

    @token = params[:token].to_s.strip

    unless user_signed_in?
      if @token.present?
        store_location_for(:user, review_company_invitation_path(token: @token))
      end
      redirect_to new_user_session_path,
                  status: :see_other,
                  alert: "Please sign in with the invited email address to respond to this invitation."
      return
    end

    @invitation = find_respondable_invitation
    unless @invitation
      @invalid_reason = "This invitation has expired, was revoked, or is no longer valid."
      if params[:invitation_id].present?
        redirect_to companies_path, status: :see_other, alert: @invalid_reason
      else
        render :invalid, status: :unprocessable_entity
      end
      return
    end

    unless @invitation.email_matches?(current_user)
      redirect_to companies_path,
                  status: :see_other,
                  alert: "This invitation was sent to #{@invitation.email}. Please sign in with that account."
      return
    end

    @company = @invitation.company

    if decision == "accept"
      membership = @invitation.accept_for!(current_user)
      unless membership
        @invalid_reason = "This invitation could not be accepted because it is no longer active."
        render :invalid, status: :unprocessable_entity
        return
      end

      NotificationService.notify_company_invitation_decision(@invitation, decision: "accepted", actor: current_user)
      redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                  status: :see_other,
                  notice: "You have joined #{@company.name} as #{membership.role_label}."
    else
      unless @invitation.decline_by!(current_user)
        @invalid_reason = "This invitation has already been processed."
        render :invalid, status: :unprocessable_entity
        return
      end

      NotificationService.notify_company_invitation_decision(@invitation, decision: "declined", actor: current_user)
      fallback_path = current_user.accessible_companies.exists? ? companies_path : root_path
      redirect_to fallback_path,
                  status: :see_other,
                  notice: "Declined invitation to join #{@company.name}."
    end
  end

  private

  def set_security_headers
    response.headers["Cache-Control"] = "no-store"
    response.headers["Referrer-Policy"] = "same-origin"
  end

  def set_company_and_authorize_manager!
    @company = Company.active.find_by(slug: params[:company_id]) || Company.active.find_by(id: params[:company_id])
    unless @company
      redirect_to companies_path, status: :see_other, alert: "Company not found."
      return
    end

    unless @company.manager?(current_user)
      redirect_to companies_path,
                  status: :see_other,
                  alert: "Not authorized. Only company owners and admins can manage team invitations."
      nil
    end
  end

  def enforce_invitation_rate_limit!
    bucket = Time.current.to_i / 3600
    cache_key = "company_invite_rate:user:#{current_user.id}:#{bucket}"
    current_count = Rails.cache.read(cache_key).to_i

    if current_count >= MAX_INVITATIONS_PER_HOUR
      redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                  status: :see_other,
                  alert: "You have reached the hourly invitation limit. Please try again later."
      return
    end

    Rails.cache.write(cache_key, current_count + 1, expires_in: 65.minutes)
  end

  def invitation_params
    params.fetch(:company_invitation, {}).permit(:email, :role)
  end

  def find_respondable_invitation
    if @token.present?
      CompanyInvitation.find_by_valid_token(@token)
    elsif params[:invitation_id].present?
      CompanyInvitation.pending_for_email(current_user.email)
                       .includes(:company, :invited_by)
                       .find_by(id: params[:invitation_id])
    end
  end

  def deliver_invitation_email!(invitation, raw_token)
    trusted_url_options = Security::TrustedUrlOptions.for_mailer(request: request)
    CompanyInvitationMailer.invite_user(invitation, raw_token, url_options: trusted_url_options).deliver_now
  rescue StandardError => e
    Rails.logger.error("[CompanyInvitationsController] Failed to deliver invitation email: #{e.class}")
  end
end
