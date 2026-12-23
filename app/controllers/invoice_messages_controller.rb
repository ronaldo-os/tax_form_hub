# frozen_string_literal: true

class InvoiceMessagesController < ApplicationController
  MAX_MESSAGES_PER_MINUTE = 20

  skip_before_action :custom_auth_redirect
  before_action :require_authenticated_user!
  before_action :set_invoice
  before_action :ensure_conversation_unlocked!, only: [:create]
  before_action :enforce_rate_limit!, only: [:create]

  def create
    raw_uploads = extract_uploaded_files
    if raw_uploads.size > InvoiceMessage::MAX_ATTACHMENTS
      respond_with_error(
        "You can attach up to #{InvoiceMessage::MAX_ATTACHMENTS} files per message.",
        status: :unprocessable_entity
      )
      return
    end

    validated_uploads = []
    raw_uploads.each do |uploaded_file|
      ok, result = InvoiceMessage.validate_uploaded_file(uploaded_file)
      unless ok
        respond_with_error(result, status: :unprocessable_entity)
        return
      end
      validated_uploads << result.merge(io: uploaded_file.tempfile)
    end

    sender_role = @invoice.purchase? ? "recipient" : "sender"
    author_company = resolve_author_company

    @message = @invoice.invoice_messages.build(
      user: current_user,
      sender_role: sender_role,
      author_name: current_user.display_name,
      author_company_name: author_company&.name,
      body: message_params[:body]
    )

    validated_uploads.each do |upload|
      upload[:io].rewind if upload[:io].respond_to?(:rewind)
      @message.attachments.attach(
        io: upload[:io],
        filename: upload[:filename],
        content_type: upload[:content_type],
        identify: false
      )
    end

    if @message.save
      total_count = @invoice.conversation_messages.count
      NotificationService.notify_invoice_message(@invoice, @message, current_user)
      broadcast_to_participants(@message, total_count)

      respond_to do |format|
        format.json do
          render json: {
            ok: true,
            count: total_count,
            message: serialize_message(@message, @invoice)
          }, status: :created
        end
        format.turbo_stream do
          render turbo_stream: [
            turbo_stream.remove("invoice_conversation_empty"),
            turbo_stream.append(
              "invoice_messages_list",
              partial: "invoices/partials/conversation_message",
              locals: { message: @message, viewer: current_user, invoice: @invoice }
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

  def download_attachment
    message = InvoiceMessage.where(invoice_id: @invoice.conversation_invoice_ids)
                            .find_by(id: params[:id])
    attachment = message&.attachments&.attachments&.includes(:blob)&.find_by(id: params[:attachment_id])

    unless attachment&.blob
      head :not_found
      return
    end

    blob = attachment.blob
    allowed_types = InvoiceMessage::ALLOWED_ATTACHMENT_TYPES.values.flatten.uniq
    unless allowed_types.include?(blob.content_type.to_s)
      head :unsupported_media_type
      return
    end

    safe_filename = InvoiceMessage.sanitize_filename(blob.filename.to_s).presence || "attachment"
    inline_preview = params[:preview].to_s == "1" && InvoiceMessage.previewable_image_content_type?(blob.content_type)
    disposition = inline_preview ? "inline" : "attachment"

    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["Content-Security-Policy"] = "default-src 'none'; sandbox"

    send_data attachment.download,
              filename: safe_filename,
              type: blob.content_type,
              disposition: disposition
  rescue ActiveStorage::FileNotFoundError
    head :not_found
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
      format.turbo_stream { head :not_found }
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
    @invoice.conversation_company_for(current_user) ||
      (@invoice.purchase? ? @invoice.recipient_company : @invoice.sale_from) ||
      current_user.company ||
      current_user.companies.active.first
  end

  def message_params
    params.fetch(:invoice_message, {}).permit(:body, attachments: [])
  end

  def extract_uploaded_files
    raw = message_params[:attachments]
    Array(raw).reject(&:blank?)
  end

  def serialize_message(message, target_invoice)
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
      attachments: serialize_attachments(message, target_invoice),
      created_at_iso: timestamp.iso8601,
      created_at_short: short_time,
      created_at_display: timestamp.strftime("%b %-d, %Y · %-I:%M %p")
    }
  end

  def serialize_attachments(message, target_invoice)
    return [] unless message.attachments.attached?

    message.attachments.attachments.includes(:blob).map do |att|
      blob = att.blob
      safe_name = InvoiceMessage.sanitize_filename(blob.filename.to_s)
      is_image = InvoiceMessage.previewable_image_content_type?(blob.content_type)
      {
        id: att.id,
        filename: safe_name,
        byte_size: blob.byte_size.to_i,
        content_type: blob.content_type,
        is_image: is_image,
        extension_label: File.extname(safe_name).delete(".").upcase.presence || "FILE",
        download_url: attachment_invoice_message_path(target_invoice, message, attachment_id: att.id),
        preview_url: is_image ? attachment_invoice_message_path(target_invoice, message, attachment_id: att.id, preview: "1") : nil
      }
    end
  end

  def broadcast_to_participants(message, total_count)
    @invoice.conversation_notification_recipients(excluding_user: current_user).each do |entry|
      recipient_user = entry[:user]
      target_invoice = entry[:invoice]
      next unless recipient_user.present? && target_invoice.present?

      Turbo::StreamsChannel.broadcast_remove_to(
        target_invoice, :conversation, recipient_user,
        target: "invoice_conversation_empty"
      )
      Turbo::StreamsChannel.broadcast_append_to(
        target_invoice, :conversation, recipient_user,
        target: "invoice_messages_list",
        partial: "invoices/partials/conversation_message",
        locals: { message: message, viewer: recipient_user, invoice: target_invoice }
      )
      Turbo::StreamsChannel.broadcast_update_to(
        target_invoice, :conversation, recipient_user,
        target: "invoice_conversation_count",
        html: total_count.to_s
      )
    end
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
