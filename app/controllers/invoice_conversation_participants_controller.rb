# frozen_string_literal: true

class InvoiceConversationParticipantsController < ApplicationController
  MAX_ADDS_PER_MINUTE = 30

  skip_before_action :custom_auth_redirect
  before_action :set_no_store_headers
  before_action :require_authenticated_user!
  before_action :set_invoice
  before_action :ensure_conversation_unlocked!, only: [ :create ]
  before_action :enforce_add_rate_limit!, only: [ :create ]

  # GET /invoices/:invoice_id/participants
  def index
    render json: build_participants_payload, status: :ok
  end

  # POST /invoices/:invoice_id/participants
  def create
    actor_side = @invoice.conversation_side_for(current_user)
    actor_company = @invoice.conversation_company_for_side(actor_side)

    unless actor_side.present? && actor_company.present? && !actor_company.tombstoned? && actor_company.member?(current_user)
      respond_with_error("You can only add team members from your own active company.", status: :forbidden)
      return
    end

    target_user_id = participant_params[:user_id].to_i
    if target_user_id <= 0
      respond_with_error("Please select a team member to add.", status: :unprocessable_entity)
      return
    end

    target_user = User.find_by(id: target_user_id)
    unless target_user && actor_company.member?(target_user)
      respond_with_error("You can only add existing members of #{actor_company.name.presence || 'your company'}.", status: :unprocessable_entity)
      return
    end

    already_in_conversation = @invoice.conversation_participant_entries.any? do |entry|
      entry[:user]&.id == target_user.id
    end
    if already_in_conversation
      respond_with_error("#{target_user.display_name} is already in this conversation.", status: :unprocessable_entity)
      return
    end

    participant = @invoice.invoice_conversation_participants.build(
      user: target_user,
      company: actor_company,
      added_by: current_user,
      side: actor_side
    )

    if participant.save
      NotificationService.notify_invoice_participant_added(
        invoice: @invoice,
        participant: participant,
        actor: current_user
      )

      respond_to do |format|
        format.json do
          render json: build_participants_payload.merge(
            notice: "Added #{target_user.display_name} to the conversation."
          ), status: :created
        end
        format.html do
          redirect_to invoice_path(@invoice, open_conversation: "true", anchor: "invoice_conversation_section"),
                      status: :see_other,
                      notice: "Added #{target_user.display_name} to the conversation."
        end
      end
    else
      respond_with_error(
        participant.errors.full_messages.first || "Unable to add participant.",
        status: :unprocessable_entity
      )
    end
  end

  # DELETE /invoices/:invoice_id/participants/:id
  def destroy
    participant = InvoiceConversationParticipant
      .where(invoice_id: @invoice.conversation_invoice_ids)
      .includes(:user, :company)
      .find_by(id: params[:id])

    unless participant
      respond_with_error("Participant not found.", status: :not_found)
      return
    end

    unless @invoice.can_remove_conversation_participant?(current_user, participant)
      respond_with_error("You are not authorized to remove this participant.", status: :forbidden)
      return
    end

    removed_name = participant.user&.display_name || "Participant"
    leaving_self = (participant.user_id == current_user.id)
    participant.destroy!

    respond_to do |format|
      format.json do
        if leaving_self && @invoice.user_id != current_user.id
          render json: {
            ok: true,
            left_conversation: true,
            redirect_url: messages_path,
            notice: "You left the conversation."
          }, status: :ok
        else
          render json: build_participants_payload.merge(
            notice: "Removed #{removed_name} from the conversation."
          ), status: :ok
        end
      end
      format.html do
        if leaving_self && @invoice.user_id != current_user.id
          redirect_to messages_path, status: :see_other, notice: "You left the conversation."
        else
          redirect_to invoice_path(@invoice, open_conversation: "true", anchor: "invoice_conversation_section"),
                      status: :see_other,
                      notice: "Removed #{removed_name} from the conversation."
        end
      end
    end
  end

  private

  def set_no_store_headers
    response.headers["Cache-Control"] = "no-store"
  end

  def require_authenticated_user!
    return if user_signed_in?

    respond_to do |format|
      format.json do
        render json: { ok: false, error: "Your session has expired. Please sign in again." }, status: :unauthorized
      end
      format.html do
        redirect_to new_user_session_path, status: :see_other, alert: "Please sign in to continue."
      end
      format.any { head :unauthorized }
    end
  end

  def set_invoice
    candidate = Invoice.includes(:recipient_company, :sale_from, :user).find_by(id: params[:invoice_id])
    if candidate&.conversation_accessible_by?(current_user)
      @invoice = candidate
      return
    end

    respond_to do |format|
      format.json do
        render json: { ok: false, error: "Invoice not found or access denied." }, status: :not_found
      end
      format.html do
        redirect_to invoices_path, status: :see_other, alert: "Invoice not found or access denied."
      end
      format.any { head :not_found }
    end
  end

  def ensure_conversation_unlocked!
    locked_reason = @invoice.conversation_locked_reason
    return if locked_reason.blank?

    respond_with_error(locked_reason, status: :unprocessable_entity)
  end

  def enforce_add_rate_limit!
    bucket = Time.current.to_i / 60
    cache_key = "invoice_participant_add_rate:user:#{current_user.id}:#{bucket}"
    current_count = Rails.cache.read(cache_key).to_i

    if current_count >= MAX_ADDS_PER_MINUTE
      respond_with_error("Too many participant changes. Please wait a moment.", status: :too_many_requests)
      return
    end

    Rails.cache.write(cache_key, current_count + 1, expires_in: 90.seconds)
  end

  def participant_params
    if params[:invoice_conversation_participant].present?
      params.require(:invoice_conversation_participant).permit(:user_id)
    else
      params.permit(:user_id)
    end
  end

  def build_participants_payload
    viewer_side = @invoice.conversation_side_for(current_user)
    viewer_company = @invoice.conversation_company_for_side(viewer_side)
    entries = @invoice.conversation_participant_entries
    participant_records_by_id = InvoiceConversationParticipant
      .where(id: entries.filter_map { |e| e[:participant_id] })
      .index_by(&:id)

    serialized_participants = entries.map do |entry|
      u = entry[:user]
      comp = entry[:company]
      rec = entry[:participant_id] ? participant_records_by_id[entry[:participant_id]] : nil
      same_side = (entry[:side] == viewer_side)
      can_remove = rec.present? && @invoice.can_remove_conversation_participant?(current_user, rec)

      {
        participant_id: entry[:participant_id],
        user_id: u.id,
        name: u.display_name,
        email: same_side ? u.email : nil,
        initials: initials_for(u.display_name),
        company_name: comp&.name.presence || (entry[:side] == "sender" ? "Sender" : "Recipient"),
        company_role: entry[:company_role],
        company_role_label: entry[:company_role].present? ? CompanyMembership.role_label_for(entry[:company_role]) : nil,
        side: entry[:side],
        is_own_company: same_side,
        is_primary: entry[:is_primary],
        is_self: (u.id == current_user.id),
        can_remove: can_remove,
        remove_url: can_remove ? invoice_participant_path(@invoice, rec) : nil
      }
    end

    addable = @invoice.conversation_addable_colleagues_for(current_user).map do |membership|
      u = membership.user
      {
        user_id: u.id,
        name: u.display_name,
        email: u.email,
        role: membership.role,
        role_label: membership.role_label
      }
    end

    {
      ok: true,
      count: serialized_participants.size,
      viewer_side: viewer_side,
      viewer_company_name: viewer_company&.name.presence,
      locked: @invoice.conversation_locked_reason.present?,
      participants: serialized_participants,
      addable_colleagues: addable
    }
  end

  def initials_for(name)
    words = name.to_s.scan(/[[:alnum:]]+/)
    if words.size >= 2
      "#{words[0][0]}#{words[1][0]}".upcase
    elsif words.size == 1
      words[0][0, 2].upcase
    else
      "U"
    end
  end

  def respond_with_error(error_message, status:)
    respond_to do |format|
      format.json do
        render json: { ok: false, error: error_message }, status: status
      end
      format.html do
        redirect_to invoice_path(@invoice, open_conversation: "true", anchor: "invoice_conversation_section"),
                    status: :see_other,
                    alert: error_message
      end
    end
  end
end
