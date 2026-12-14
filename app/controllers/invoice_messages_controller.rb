# frozen_string_literal: true

class InvoiceMessagesController < ApplicationController
  MAX_MESSAGES_PER_MINUTE = 20

  skip_before_action :custom_auth_redirect
  before_action :require_authenticated_user!
  before_action :set_invoice
  before_action :ensure_conversation_unlocked!
  before_action :enforce_rate_limit!

  def create
    sender_role = @invoice.purchase? ? "recipient" : "sender"
    author_company = resolve_author_company

    @message = @invoice.invoice_messages.build(
      user: current_user,
      sender_role: sender_role,
      author_name: current_user.display_name,
      author_company_name: author_company&.name,
      body: message_params[:body]
    )

    if @message.save
      total_count = @invoice.conversation_messages.count
      NotificationService.notify_invoice_message(@invoice, @message, current_user)
      broadcast_to_counterpart(@message, total_count)

      respond_to do |format|
        format.json do
          render json: {
            ok: true,
            count: total_count,
            message: serialize_message(@message)
          }, status: :created
        end
        format.turbo_stream do
          render turbo_stream: [
            turbo_stream.remove("invoice_conversation_empty"),
            turbo_stream.append(
              "invoice_messages_list",
              partial: "invoices/partials/conversation_message",
              locals: { message: @message, viewer: current_user }
            ),
            turbo_stream.update("invoice_conversation_count", total_count.to_s)
          ]
        end
        format.html do
          redirect_to invoice_path(@invoice, anchor: "invoice_conversation_section"),
                      status: :see_other,
                      notice: "Message sent."
        end
      end
    else
      error_message = @message.errors.full_messages.first || "Unable to send message."
      respond_with_error(error_message, status: :unprocessable_entity)
    end
  end

  private

  def require_authenticated_user!
    return if user_signed_in?

    respond_to do |format|
      format.json do
        render json: { ok: false, error: "Your session has expired. Please sign in again." }, status: :unauthorized
      end
      format.turbo_stream { head :unauthorized }
      format.html do
        redirect_to new_user_session_path, status: :see_other, alert: "Please sign in to continue."
      end
    end
  end

  def set_invoice
    @invoice = current_user.invoices
      .includes(:recipient_company, :sale_from)
      .find_by(id: params[:invoice_id])

    return if @invoice

    respond_to do |format|
      format.json do
        render json: { ok: false, error: "Invoice not found or access denied." }, status: :not_found
      end
      format.turbo_stream { head :not_found }
      format.html do
        redirect_to invoices_path, status: :see_other, alert: "Invoice not found or access denied."
      end
    end
  end

  def ensure_conversation_unlocked!
    locked_reason = @invoice.conversation_locked_reason
    return if locked_reason.blank?

    respond_with_error(locked_reason, status: :unprocessable_entity)
  end

  def enforce_rate_limit!
    bucket = Time.current.to_i / 60
    cache_key = "invoice_msg_rate:user:#{current_user.id}:#{bucket}"
    current_count = Rails.cache.read(cache_key).to_i

    if current_count >= MAX_MESSAGES_PER_MINUTE
      respond_with_error(
        "You are sending messages too quickly. Please wait a moment before sending another message.",
        status: :too_many_requests
      )
      return
    end

    Rails.cache.write(cache_key, current_count + 1, expires_in: 90.seconds)
  end

  def resolve_author_company
    if @invoice.purchase?
      @invoice.recipient_company || current_user.company || current_user.companies.active.first
    else
      @invoice.sale_from || current_user.company || current_user.companies.active.first
    end
  end

  def message_params
    params.fetch(:invoice_message, {}).permit(:body)
  end

  def serialize_message(message)
    timestamp = message.created_at.in_time_zone
    short_time = if timestamp.to_date == Time.current.in_time_zone.to_date
                   timestamp.strftime("%-I:%M %p")
                 else
                   timestamp.strftime("%b %-d, %-I:%M %p")
                 end
    {
      id: message.id,
      author_name: message.display_author_name,
      author_company_name: message.display_company_name,
      author_initials: message.author_initials,
      sender_role: message.sender_role,
      role_label: message.role_label,
      is_own: true,
      body: message.body,
      created_at_iso: timestamp.iso8601,
      created_at_short: short_time,
      created_at_display: timestamp.strftime("%b %-d, %Y · %-I:%M %p")
    }
  end

  def broadcast_to_counterpart(message, total_count)
    counterpart = @invoice.counterpart_invoice
    return unless counterpart&.user.present?

    Turbo::StreamsChannel.broadcast_remove_to(
      counterpart, :conversation, counterpart.user,
      target: "invoice_conversation_empty"
    )
    Turbo::StreamsChannel.broadcast_append_to(
      counterpart, :conversation, counterpart.user,
      target: "invoice_messages_list",
      partial: "invoices/partials/conversation_message",
      locals: { message: message, viewer: counterpart.user }
    )
    Turbo::StreamsChannel.broadcast_update_to(
      counterpart, :conversation, counterpart.user,
      target: "invoice_conversation_count",
      html: total_count.to_s
    )
  rescue StandardError => e
    Rails.logger.warn("[InvoiceMessagesController] Live broadcast skipped: #{e.class}")
  end

  def respond_with_error(error_message, status:)
    respond_to do |format|
      format.json do
        render json: { ok: false, error: error_message }, status: status
      end
      format.turbo_stream do
        head status
      end
      format.html do
        redirect_to invoice_path(@invoice, anchor: "invoice_conversation_section"),
                    status: :see_other,
                    alert: error_message
      end
    end
  end
end
