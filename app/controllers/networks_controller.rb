# frozen_string_literal: true

class NetworksController < ApplicationController
  before_action :authenticate_user!
  include HttpCaching

  before_action :disable_cache_headers, only: [:index]

  INVITE_EMAIL_REGEX = /\A[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}\z/
  MAX_INVITES_PER_HOUR = 10
  INVITE_TOKEN_TTL = NetworkInvitationMailer::INVITE_TOKEN_TTL
  REQUEST_RESEND_COOLDOWN = 60.seconds

  def index
    my_company_ids = owned_company_ids

    @networks = current_user.approved_networks
                            .includes(company: { profile_image_attachment: :blob })
                            .order("companies.name ASC")

    @pending_sent_networks = current_user.pending_networks
                                         .includes(company: { profile_image_attachment: :blob })
                                         .order(created_at: :desc)

    @incoming_requests = if my_company_ids.any?
                           Network.active_pending
                                  .where(company_id: my_company_ids)
                                  .where.not(user_id: current_user.id)
                                  .includes(:company, user: [:company, :companies])
                                  .order(created_at: :desc)
                         else
                           Network.none
                         end

    connected_ids = @networks.map(&:company_id)
    if connected_ids.any?
      sale_company_ids = Invoice.where(user_id: current_user.id, invoice_type: "sale", recipient_company_id: connected_ids)
                                .distinct
                                .pluck(:recipient_company_id)

      supplier_scope = Invoice.where(invoice_type: "purchase", sale_from_id: connected_ids)
      supplier_scope = if my_company_ids.any?
                         supplier_scope.where("user_id = ? OR recipient_company_id IN (?)", current_user.id, my_company_ids)
                       else
                         supplier_scope.where(user_id: current_user.id)
                       end
      purchase_company_ids = supplier_scope.distinct.pluck(:sale_from_id)

      @with_invoices_company_ids = (sale_company_ids + purchase_company_ids).to_set
      @recent_network_count = @networks.count { |n| n.created_at && n.created_at >= 30.days.ago }
      @has_contact_count = @networks.count { |n| n.company&.phone.present? || n.company&.email_address.present? }
      @has_website_count = @networks.count { |n| n.company&.website.present? }
      @connected_industries = @networks.filter_map { |n| n.company&.industry.presence }.uniq.sort
      @connected_ownerships = @networks.filter_map { |n| n.company&.ownership.presence }.uniq.sort
    else
      @with_invoices_company_ids = Set.new
      @recent_network_count = 0
      @has_contact_count = 0
      @has_website_count = 0
      @connected_industries = []
      @connected_ownerships = []
    end

    if params[:query].present?
      cleaned_query = params[:query].to_s.strip
      msg = "%#{cleaned_query}%"
      connected_company_ids = current_user.connected_company_ids
      pending_company_ids = current_user.pending_networks.pluck(:company_id)
      existing_ids = (connected_company_ids + pending_company_ids + my_company_ids).uniq

      if cleaned_query.match?(INVITE_EMAIL_REGEX)
        normalized_email = cleaned_query.downcase
        matched_companies = find_companies_by_email(normalized_email)

        if normalized_email == current_user.email.to_s.downcase || matched_companies.any? { |c| my_company_ids.include?(c.id) }
          @own_company_match = true
          @search_results = []
        elsif (connected_match = matched_companies.find { |c| connected_company_ids.include?(c.id) })
          @already_connected_match = connected_match
          @search_results = []
        elsif (pending_match = matched_companies.find { |c| pending_company_ids.include?(c.id) })
          @pending_request_match = pending_match
          @search_results = []
        else
          @search_results = matched_companies.reject { |c| existing_ids.include?(c.id) }
        end
      else
        @search_results = Company.deliverable
                                 .with_attached_profile_image
                                 .where("name ILIKE ?", msg)
                                 .where.not(id: existing_ids)
                                 .limit(20)
      end
    end

    respond_to do |format|
      format.html
      format.json do
        if params[:query].present?
          msg = "%#{params[:query]}%"
          network_companies = current_user.connected_companies.deliverable.where("name ILIKE ?", msg)

          existing_ids = current_user.connected_company_ids + current_user.pending_networks.pluck(:company_id) + current_user.company_ids
          other_companies = Company.deliverable.where("name ILIKE ?", msg).where.not(id: existing_ids).limit(20)

          render json: { network: network_companies.as_json(methods: [:address, :tax_id_number, :website, :industry, :ownership, :phone, :description, :size, :share_capital, :registration_address, :email_address, :company_id_type, :company_id_number, :tax_id_type, :internal_identifier, :country]),
                         other: other_companies.as_json(methods: [:address, :tax_id_number, :website, :industry, :ownership, :phone, :description, :size, :share_capital, :registration_address, :email_address, :company_id_type, :company_id_number, :tax_id_type, :internal_identifier, :country]) }
        else
          render json: { network: current_user.connected_companies.deliverable.as_json(methods: [:address, :tax_id_number, :website, :industry, :ownership, :phone, :description, :size, :share_capital, :registration_address, :email_address, :company_id_type, :company_id_number, :tax_id_type, :internal_identifier, :country]),
                         other: [] }
        end
      end
    end
  end

  def create
    company = Company.find(params[:company_id])

    if !company.deliverable_recipient?
      redirect_to networks_path, status: :see_other, alert: "This company account is no longer active."
      return
    end

    if current_user.connected_companies.include?(company)
      redirect_to networks_path, status: :see_other, alert: "Company is already in your network."
      return
    end

    if owned_company_ids.include?(company.id)
      redirect_to networks_path, status: :see_other, alert: "You cannot add your own company to your network."
      return
    end

    if current_user.pending_networks.exists?(company_id: company.id)
      redirect_to networks_path, status: :see_other, alert: "A partner request to #{company.name} is already pending approval."
      return
    end

    if send_partner_approval_request!(company)
      redirect_to networks_path,
                  status: :see_other,
                  notice: "Partner request sent to #{company.name} (#{@sent_recipient_email}). Waiting for their approval."
    else
      redirect_to networks_path(query: params[:query]),
                  status: :see_other,
                  alert: @partner_request_error || "Failed to send partner request."
    end
  end

  def approve
    network = find_incoming_pending_network
    unless network
      redirect_to networks_path, status: :see_other, alert: "Partner request not found or already responded to."
      return
    end

    if network.approve!(reciprocal: true)
      dispatch_decision_notifications(network, decision: "approved")
      redirect_to networks_path,
                  status: :see_other,
                  notice: "Approved partner request from #{network.requester_display_name}."
    else
      redirect_to networks_path, status: :see_other, alert: "This partner request has already been processed."
    end
  end

  def reject
    network = find_incoming_pending_network
    unless network
      redirect_to networks_path, status: :see_other, alert: "Partner request not found or already responded to."
      return
    end

    if network.reject!
      dispatch_decision_notifications(network, decision: "rejected")
      redirect_to networks_path,
                  status: :see_other,
                  notice: "Declined partner request from #{network.requester_display_name}."
    else
      redirect_to networks_path, status: :see_other, alert: "This partner request has already been processed."
    end
  end

  def resend
    network = current_user.pending_networks.includes(:company).find_by(id: params[:id])
    unless network
      redirect_to networks_path, status: :see_other, alert: "Pending partner request not found."
      return
    end

    if network.approval_sent_at.present? && network.approval_sent_at > REQUEST_RESEND_COOLDOWN.ago
      redirect_to networks_path,
                  status: :see_other,
                  alert: "Approval email was just sent to #{network.company.name}. Please wait a minute before resending."
      return
    end

    if send_partner_approval_request!(network.company, existing_network: network)
      redirect_to networks_path,
                  status: :see_other,
                  notice: "Partner approval email resent to #{network.company.name} (#{@sent_recipient_email})."
    else
      redirect_to networks_path,
                  status: :see_other,
                  alert: @partner_request_error || "Could not resend partner approval email."
    end
  end

  def destroy
    @network = current_user.networks.includes(company: :user).find(params[:id])
    company = @network.company
    company_id = @network.company_id
    company_name = company.name
    was_pending = @network.pending?
    was_approved = @network.approved?

    removed_reciprocals = @network.disconnect_mutually!

    if was_approved
      dispatch_partner_removed_notifications(company)
      set_undo_flash(
        action: "network_remove",
        data: {
          company_id: company_id,
          previous_status: "approved",
          reciprocals: removed_reciprocals
        },
        return_to: networks_path
      )
      redirect_to networks_path, status: :see_other, notice: "#{company_name} removed from your network."
    elsif was_pending
      redirect_to networks_path, status: :see_other, notice: "Partner request to #{company_name} canceled."
    else
      redirect_to networks_path, status: :see_other, notice: "#{company_name} removed."
    end
  end

  def invite
    invite_params = params.fetch(:invite_company, params).permit(:company_name, :email, :message)
    company_name = invite_params[:company_name].to_s.gsub(/[\r\n\t]+/, " ").strip
    email = invite_params[:email].to_s.strip.downcase
    message = invite_params[:message].to_s.strip

    if company_name.length > 150
      redirect_to networks_path, status: :see_other, alert: "Company name must be 150 characters or fewer."
      return
    end

    if email.blank? || email.length > 254 || !email.match?(INVITE_EMAIL_REGEX)
      redirect_to networks_path, status: :see_other, alert: "Please enter a valid email address."
      return
    end

    if message.length > 500
      redirect_to networks_path, status: :see_other, alert: "Personal note must be 500 characters or fewer."
      return
    end

    if email == current_user.email.to_s.downcase
      redirect_to networks_path, status: :see_other, alert: "You cannot invite your own email address."
      return
    end

    # Check if the company or user is already registered on Tax Form Hub
    existing_user = User.find_by("LOWER(email) = ?", email)
    candidate_companies = find_companies_by_email(email)
    my_company_ids = owned_company_ids
    connected_company_ids = current_user.connected_company_ids
    pending_company_ids = current_user.pending_networks.pluck(:company_id)

    if candidate_companies.any? { |c| my_company_ids.include?(c.id) }
      redirect_to networks_path, status: :see_other, alert: "You cannot invite your own company."
      return
    end

    if (already_connected_company = candidate_companies.find { |c| connected_company_ids.include?(c.id) })
      redirect_to networks_path,
                  status: :see_other,
                  alert: "You are already connected with #{already_connected_company.name} (#{email})."
      return
    end

    if (pending_company = candidate_companies.find { |c| pending_company_ids.include?(c.id) })
      redirect_to networks_path,
                  status: :see_other,
                  alert: "A partner request to #{pending_company.name} (#{email}) is already pending approval."
      return
    end

    if (existing_company = candidate_companies.first)
      if send_partner_approval_request!(existing_company)
        redirect_to networks_path,
                    status: :see_other,
                    notice: "#{existing_company.name} is already registered. A partner approval request has been emailed to #{@sent_recipient_email}."
      else
        redirect_to networks_path,
                    status: :see_other,
                    alert: @partner_request_error || "Unable to send partner request to #{existing_company.name}."
      end
      return
    end

    if existing_user.present?
      redirect_to networks_path,
                  status: :see_other,
                  alert: "#{email} is already registered on Tax Form Hub, but has not set up a company profile yet."
      return
    end

    # Rate limit invitations per user and per recipient email to prevent email abuse
    user_rate_key = "network_invite_rate:user:#{current_user.id}"
    recipient_rate_key = "network_invite_rate:user:#{current_user.id}:recipient:#{Digest::SHA256.hexdigest(email)}"

    if Rails.cache.read(recipient_rate_key).present?
      redirect_to networks_path, status: :see_other, alert: "An invitation was already sent to #{email} recently. Please wait before resending."
      return
    end

    sent_count = Rails.cache.read(user_rate_key).to_i
    if sent_count >= MAX_INVITES_PER_HOUR
      redirect_to networks_path, status: :see_other, alert: "You have reached the hourly invitation limit. Please try again later."
      return
    end

    expires_at = INVITE_TOKEN_TTL.from_now
    invite_token = Rails.application.message_verifier(:network_company_invite).generate(
      {
        inviter_id: current_user.id,
        company_name: company_name.presence,
        email: email,
        expires_at: expires_at.iso8601
      },
      expires_in: INVITE_TOKEN_TTL,
      purpose: :network_company_invite
    )

    begin
      trusted_url_options = Security::TrustedUrlOptions.for_mailer(request: request)
      NetworkInvitationMailer.invite_company(
        inviter: current_user,
        company_name: company_name.presence,
        recipient_email: email,
        invite_token: invite_token,
        message: message.presence,
        signup_url: new_user_registration_url(invite_token: invite_token, **trusted_url_options),
        expires_in: INVITE_TOKEN_TTL,
        expires_at: expires_at
      ).deliver_later

      Rails.cache.write(user_rate_key, sent_count + 1, expires_in: 1.hour)
      Rails.cache.write(recipient_rate_key, true, expires_in: 15.minutes)

      notice_target = company_name.present? ? "#{company_name} (#{email})" : email
      redirect_to networks_path, status: :see_other, notice: "Invitation sent to #{notice_target}."
    rescue StandardError => e
      Rails.logger.error "[NetworksController#invite] Failed to queue invitation email: #{e.class} - #{e.message}"
      redirect_to networks_path, status: :see_other, alert: "Unable to send the invitation right now. Please try again later."
    end
  end

  private

  def owned_company_ids
    (current_user.company_ids + [current_user.company_id]).compact.uniq
  end

  def find_incoming_pending_network
    my_ids = owned_company_ids
    return nil if my_ids.empty?

    Network.pending
           .where(company_id: my_ids)
           .where.not(user_id: current_user.id)
           .includes(:company, user: [:company, :companies])
           .find_by(id: params[:id])
  end

  def send_partner_approval_request!(company, existing_network: nil)
    recipient_email = company.email_address.presence || company.user&.email
    if recipient_email.blank?
      @partner_request_error = "#{company.name} does not have a contact email configured for partner approvals."
      return false
    end

    network = existing_network || current_user.networks.find_or_initialize_by(company: company)
    was_new_record = network.new_record?
    previous_attrs = network.persisted? ? network.attributes.slice("status", "approval_token_digest", "approval_sent_at", "approval_expires_at", "responded_at") : nil

    raw_token = network.generate_approval_token!
    trusted_url_options = Security::TrustedUrlOptions.for_mailer(request: request)

    begin
      # Deliver synchronously so raw approval tokens never leak into ActiveJob/Redis
      # and SMTP failures cleanly roll back the pending request.
      NetworkConnectionMailer.partner_request(
        network,
        raw_token,
        url_options: trusted_url_options
      ).deliver_now

      NotificationService.notify_network_request_received(network)
      set_undo_flash(action: "network_add", data: { company_id: company.id }, return_to: networks_path) if existing_network.nil?

      @sent_recipient_email = recipient_email
      true
    rescue StandardError => e
      if was_new_record
        network.destroy
      elsif previous_attrs.present?
        network.update_columns(previous_attrs.merge("updated_at" => Time.current))
      end
      Rails.logger.error "[NetworksController#send_partner_approval_request!] Failed to send partner approval email: #{e.class}"
      @partner_request_error = "Could not send partner approval email to #{company.name}. Please try again."
      false
    end
  end

  def dispatch_decision_notifications(network, decision:)
    NotificationService.notify_network_request_decision(network, decision: decision)
    NetworkConnectionMailer.partner_request_decision(
      network,
      decision: decision,
      url_options: Security::TrustedUrlOptions.for_mailer(request: request)
    ).deliver_later
  rescue StandardError => e
    Rails.logger.error "[NetworksController#dispatch_decision_notifications] #{e.class}"
  end

  def dispatch_partner_removed_notifications(company)
    return if company.blank? || company.tombstoned? || company.user.blank?
    return if company.user_id == current_user.id

    NotificationService.notify_network_partner_removed(company: company, remover: current_user)
    NetworkConnectionMailer.partner_removed(
      company: company,
      remover: current_user,
      removed_at: Time.current,
      url_options: Security::TrustedUrlOptions.for_mailer(request: request)
    ).deliver_later
  rescue StandardError => e
    Rails.logger.error "[NetworksController#dispatch_partner_removed_notifications] #{e.class}"
  end

  def find_companies_by_email(email)
    normalized_email = email.to_s.strip.downcase
    return [] if normalized_email.blank?

    companies = Company.active
                       .with_attached_profile_image
                       .where("LOWER(email_address) = ?", normalized_email)
                       .to_a

    user = User.find_by("LOWER(email) = ?", normalized_email)
    if user
      companies << user.company if user.company.present? && !user.company.tombstoned?
      companies.concat(user.companies.active.with_attached_profile_image.to_a)
    end

    companies.compact.uniq(&:id)
  end
end
