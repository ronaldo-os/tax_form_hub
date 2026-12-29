class InvoicesController < ApplicationController
  include DatatablesServerSide
  include HttpCaching

  VALID_INVOICE_TABS = %w[sales-invoices purchase-invoices sent-quotes received-quotes].freeze
  VALID_INVOICE_SUBTABS = %w[active archived].freeze

  before_action :set_form_resources, only: [:new, :edit, :create, :update]
  before_action :disable_cache_headers, only: [:index, :show, :export_csv]
  before_action :store_invoice_back_url, only: [:show]
  before_action -> { store_back_url(:invoice_edit_back_url) }, only: [:edit]

  # Server-side DataTables processing endpoint
  # Returns JSON data for DataTables to reduce initial page load
  def datatable_data
    datatable = InvoiceDatatable.new(view_context, current_user, datatable_options)
    render_datatable_json(datatable)
  end

  # CSV Export endpoint for filtered invoice records (Bookkeeping & Financial Reporting)
  def export_csv
    datatable = InvoiceDatatable.new(view_context, current_user, datatable_options)
    records = datatable.filtered_records

    # Generate filename based on filters: e.g. invoices_sales_paid_active_2026-09-23_1430.csv
    prefix_parts = ['invoices']
    if params[:tab].present?
      prefix_parts << params[:tab].to_s.tr('-', '_')
    elsif params[:invoice_type].present?
      prefix_parts << (params[:quote] == 'true' ? "#{params[:invoice_type]}_quotes" : "#{params[:invoice_type]}_invoices")
    end

    status_filter = datatable.send(:column_search_value, 'status') || datatable.send(:column_search_value, '5') || params[:status]
    if status_filter.present?
      clean_status = status_filter.to_s.gsub(/[\^\$]/, '').downcase
      prefix_parts << clean_status if clean_status.present?
    end

    prefix_parts << (params[:archived] == 'true' ? 'archived' : 'active')
    timestamp = Time.current.strftime('%Y-%m-%d_%H%M%S')
    filename = "#{prefix_parts.join('_')}_#{timestamp}.csv"

    exporter = InvoiceCsvExporter.new(records, invoice_type: params[:invoice_type], tab: params[:tab])
    csv_data = exporter.generate

    response.headers['X-Total-Count'] = records.count.to_s

    send_data csv_data,
              type: 'text/csv; charset=utf-8',
              disposition: "attachment; filename=\"#{filename}\""
  end

  def index
    # Cache expensive computations, invalidating when invoice data changes
    last_updated_at = current_user.invoices.maximum(:updated_at)
    cache_key = [
      "invoices_index_stats",
      current_user.id,
      current_user.invoices.count,
      last_updated_at&.utc&.to_fs(:usec)
    ]

    @invoices_data = Rails.cache.fetch(cache_key, expires_in: 15.minutes) do
      # Month ranges (use Time.current so it respects time zone)
      current_month_range = Time.current.beginning_of_month..Time.current.end_of_month
      last_month_range    = 1.month.ago.beginning_of_month..1.month.ago.end_of_month

      sales_scope = current_user.invoices.where(invoice_type: "sale", archived: false).where.not(invoice_category: "quote")
      purchase_scope = current_user.invoices.where(invoice_type: "purchase", archived: false).where.not(invoice_category: "quote")

      # Summary stats
      invoice_totals_sale     = build_invoice_stats(sales_scope, current_month_range, last_month_range)
      invoice_totals_purchase = build_invoice_stats(purchase_scope, current_month_range, last_month_range)

      # Trend graph data (last 6 months)
      invoice_trends_sale     = build_invoice_trends(sales_scope)
      invoice_trends_purchase = build_invoice_trends(purchase_scope)

      {
        invoice_totals_sale: invoice_totals_sale,
        invoice_totals_purchase: invoice_totals_purchase,
        invoice_trends_sale: invoice_trends_sale,
        invoice_trends_purchase: invoice_trends_purchase
      }
    end

    # Assign cached data to instance variables
    @invoice_totals_sale = @invoices_data[:invoice_totals_sale]
    @invoice_totals_purchase = @invoices_data[:invoice_totals_purchase]
    @invoice_trends_sale = @invoices_data[:invoice_trends_sale]
    @invoice_trends_purchase = @invoices_data[:invoice_trends_purchase]

    @active_tab = VALID_INVOICE_TABS.include?(params[:tab].to_s) ? params[:tab].to_s : 'sales-invoices'
    @active_subtab = params[:subtab].to_s.downcase == 'archived' ? 'archived' : 'active'
    @active_status = params[:status].to_s.downcase.presence || 'total'

    respond_to do |format|
      format.html
      format.csv { export_csv }
    end
  end


  def show
    # Eager load associations only if needed (based on response format)
    # load associations needed for view and PDF; include sale_from so we can
    # show the sender company without extra queries
    @invoice = current_user.invoices
      .includes(:recipient_company, :sale_from, :ship_from_location, :remit_to_location, :tax_representative_location)
      .find_by(id: params[:id])

    unless @invoice
      other_invoice = Invoice
        .includes(:recipient_company, :sale_from, :ship_from_location, :remit_to_location, :tax_representative_location)
        .find_by(id: params[:id])

      if other_invoice&.conversation_participant?(current_user)
        @invoice = other_invoice
      elsif other_invoice
        target_type = (other_invoice.invoice_type == "sale" ? "purchase" : "sale")
        counterpart = current_user.invoices.find_by(
          invoice_number: other_invoice.invoice_number,
          invoice_type: target_type
        ) || current_user.invoices.find_by(invoice_number: other_invoice.invoice_number)

        if counterpart
          redirect_params = params.permit(:tab, :subtab, :open_conversation).to_h.symbolize_keys
          redirect_to invoice_path(counterpart, redirect_params), status: :see_other
          return
        end
      end

      unless @invoice
        redirect_to invoices_path, alert: "Invoice not found or access denied."
        return
      end
    end

    @invoice_back_url = resolve_invoice_back_url
    @invoices_breadcrumb_url = resolve_invoices_breadcrumb_url
    @current_invoice_tab, @current_invoice_subtab = resolve_current_invoice_tab_state

    @is_invoice_owner = (@invoice.user_id == current_user.id)
    @recipient_company = @invoice.recipient_company
    @sender_company = @invoice.sale_from || @invoice.user&.company
    @recipient_companies = current_user.connected_companies
    @locations_by_type = current_user.locations.group_by(&:location_type)

    @ship_from_location = @invoice.ship_from_location
    @remit_to_location_id = @invoice.remit_to_location
    @tax_representative_location_id = @invoice.tax_representative_location
    @invoice_messages = @invoice.conversation_messages
    @conversation_participants = @invoice.conversation_participant_entries
    @conversation_addable_colleagues = @invoice.conversation_addable_colleagues_for(current_user)

    if params[:open_conversation].to_s == "true"
      marked = current_user.notifications
                           .unread
                           .where(action: %w[invoice_message invoice_conversation_participant_added], notifiable_type: "Invoice", notifiable_id: @invoice.id)
                           .update_all(read_at: Time.current, updated_at: Time.current)
      current_user.reset_unread_notifications_count! if marked.positive?
    end

    respond_to do |format|
      format.html
      format.json { render json: @invoice.as_json(include: :recipient_company) }
      format.js
      format.any(:pdf, :html) do
        render partial: "invoices/partials/invoice_card", locals: { invoice: @invoice }, layout: "pdf"
      end
    end
  end

  def pdf_partial
    # Load the invoice with necessary associations for PDF rendering
    @invoice = current_user.invoices
      .includes(:recipient_company, :sale_from, :ship_from_location, :remit_to_location, :tax_representative_location)
      .find_by(id: params[:id])

    unless @invoice
      other_invoice = Invoice
        .includes(:recipient_company, :sale_from, :ship_from_location, :remit_to_location, :tax_representative_location)
        .find_by(id: params[:id])
      if other_invoice&.conversation_participant?(current_user)
        @invoice = other_invoice
      elsif other_invoice
        target_type = (other_invoice.invoice_type == "sale" ? "purchase" : "sale")
        @invoice = current_user.invoices
          .includes(:recipient_company, :sale_from, :ship_from_location, :remit_to_location, :tax_representative_location)
          .find_by(invoice_number: other_invoice.invoice_number, invoice_type: target_type) ||
          current_user.invoices
          .includes(:recipient_company, :sale_from, :ship_from_location, :remit_to_location, :tax_representative_location)
          .find_by(invoice_number: other_invoice.invoice_number)
      end
    end

    unless @invoice
      head :not_found
      return
    end

    # Required variables for _invoice_card partial
    @recipient_company = @invoice.recipient_company
    @sender_company = @invoice.sale_from || @invoice.user.company
    @ship_from_location = @invoice.ship_from_location
    @remit_to_location_id = @invoice.remit_to_location
    @tax_representative_location_id = @invoice.tax_representative_location

    # Render the same partial used in the "view invoice" page for visual parity
    render partial: "invoices/partials/invoice_card", locals: { invoice: @invoice }, layout: false
  end

  def preview
    # Initialize a new invoice from params without saving
    clean_params = invoice_params.deep_dup
    clean_params.delete(:line_items_attributes)
    clean_params.delete(:attachments)
    normalize_json_fields!(clean_params)

    # If we have an ID, it's an edit; but we want to show the NEW data from params
    @invoice = if params[:id].present?
                 current_user.invoices.find(params[:id]).tap { |inv| inv.assign_attributes(clean_params) }
               else
                 current_user.invoices.build(clean_params)
               end

    @invoice.invoice_type ||= "sale"
    @invoice.status ||= "draft"
    
    # Process line items from params
    if params[:invoice][:line_items_attributes].present?
      processed_items = params[:invoice][:line_items_attributes].values.map do |line_item|
        line_item[:optional_fields] = process_optional_fields(line_item[:optional_fields]) if line_item[:optional_fields].present?
        normalize_subscription_line_item_quantity!(line_item)
        normalize_subscription_end_dates!(line_item)
        line_item
      end
      @invoice.line_items_data = processed_items
    end

    # Set up required variables for _invoice_card partial
    @recipient_company = Company.find_by(id: @invoice.recipient_company_id)
    @sender_company = @invoice.sale_from || current_user.company
    @ship_from_location = Location.find_by(id: @invoice.ship_from_location_id)
    @remit_to_location_id = Location.find_by(id: @invoice.remit_to_location_id)
    @tax_representative_location_id = Location.find_by(id: @invoice.tax_representative_location_id)

    render partial: "invoices/partials/invoice_card", locals: { invoice: @invoice }, layout: false
  end

  def new

    if params[:template_id].present?
      template = Invoice.find(params[:template_id])

      @invoice = Invoice.new(
        template.attributes.except("id", "created_at", "updated_at", "status", "invoice_number", "user_id")
      )

      @invoice.user_id = current_user.id
      @invoice.status = "draft"
      @invoice.invoice_type ||= "sale"

      @invoice.line_items_data = template.line_items_data if template.line_items_data.present?

      # Flags for template case → copy values directly
      @save_payment_terms_for_future = template.save_payment_terms_for_future
      @save_notes_for_future         = template.save_notes_for_future
      @save_footer_notes_for_future  = template.save_footer_notes_for_future

    elsif params[:original_invoice_id].present?
      original = Invoice.find(params[:original_invoice_id])
      @invoice = Invoice.new(
        user_id: current_user.id,
        invoice_category: "credit_note",
        credit_note_original_invoice_id: original.id,
        status: "draft",
        invoice_type: original.invoice_type,
        recipient_company_id: original.recipient_company_id,
        sale_from_id: original.sale_from_id,
        currency: original.currency.presence || current_user.currency.presence || "PHP"
      )
      @suggested_invoice_number = next_invoice_number_suggestion(@invoice.invoice_type, @invoice.invoice_category)
    else
      @invoice = Invoice.new(
        invoice_type: params[:invoice_type] || 'sale',
        invoice_category: params[:category] || 'standard',
        currency: current_user.currency.presence || "PHP"
      )
      if params[:recipient_company_id].present?
        prefill_company = Company.where.not(id: current_user.company_ids).find_by(id: params[:recipient_company_id])
        @invoice.recipient_company_id = prefill_company.id if prefill_company
      end
      last_invoice = current_user.invoices.where(invoice_type: @invoice.invoice_type, invoice_category: @invoice.invoice_category).order(created_at: :desc).first
      @suggested_invoice_number = Invoice.next_invoice_number_for_user(current_user, @invoice.invoice_type, @invoice.invoice_category)
      if last_invoice
        @recipient_note = last_invoice.recipient_note if last_invoice.save_notes_for_future
        @footer_notes   = last_invoice.footer_notes   if last_invoice.save_footer_notes_for_future
        @payment_terms  = last_invoice.payment_terms  if last_invoice.save_payment_terms_for_future

        @save_payment_terms_for_future = last_invoice.save_payment_terms_for_future
        @save_notes_for_future         = last_invoice.save_notes_for_future
        @save_footer_notes_for_future  = last_invoice.save_footer_notes_for_future
      else
        @save_payment_terms_for_future = false
        @save_notes_for_future         = false
        @save_footer_notes_for_future  = false
      end
    end
    set_form_resources
  end

  def edit
    @invoice = current_user.invoices.find(params[:id])
    set_form_resources
  end

  def create
    clean_params = invoice_params.deep_dup
    clean_params.delete(:line_items_attributes)

    # Normalize JSON fields
    normalize_json_fields!(clean_params)

    @invoice = current_user.invoices.build(clean_params)
    @invoice.invoice_type ||= "sale"
    @invoice.status ||= "draft"

    if params[:invoice][:line_items_attributes].present?
      processed_items = params[:invoice][:line_items_attributes].values.map do |line_item|
        line_item[:optional_fields] = process_optional_fields(line_item[:optional_fields]) if line_item[:optional_fields].present?
        normalize_subscription_line_item_quantity!(line_item)
        normalize_subscription_end_dates!(line_item)
        line_item
      end
      @invoice.line_items_data = processed_items
    end

    if @invoice.save
      ActivityLogger.log_invoice_created(@invoice, current_user)
      category_name = @invoice.standard? ? "Invoice" : @invoice.invoice_category.humanize
      redirect_to invoices_path, notice: "#{category_name} created successfully."
    else
      set_form_resources
      respond_to do |format|
        format.turbo_stream do
          messages = @invoice.errors.full_messages
          html = if messages.size > 1
                   "<ol class='mb-0 ps-3'>#{messages.map { |m| "<li>#{m}</li>" }.join}</ol>"
                 else
                   "<span>#{messages.first}</span>"
                 end
          render turbo_stream: turbo_stream.append("main_content_div", %(
            <div class="custom_tfh_alert alert alert-dismissible show d-flex align-items-start" role="alert">
              <i class="fa-solid fa-circle-exclamation me-2 mt-1 alert_text_danger"></i>
              <div>#{html}</div>
            </div>
          ))
        end
        format.html do
          flash.now[:alert] = @invoice.errors.full_messages.join("<br />") if @invoice.errors.any?
          render :new, status: :unprocessable_entity
        end
      end
    end
  end

  def update
    @invoice = current_user.invoices.find(params[:id])
    previous_grand_total = @invoice.grand_total
    previous_status = @invoice.status

    # Handle removing attachments
    if params[:invoice][:remove_attachment_ids].present?
      params[:invoice][:remove_attachment_ids].each do |attach_id|
        attachment = @invoice.attachments.find_by(id: attach_id)
        attachment&.purge
      end
    end

    clean_params = invoice_params.deep_dup
    clean_params.delete(:attachments)

    # Normalize JSON fields
    normalize_json_fields!(clean_params)

    # Process line items
    if clean_params[:line_items_attributes].present?
      processed_items = clean_params[:line_items_attributes].values.map do |line_item|
        if line_item[:optional_fields].present?
          line_item[:optional_fields] = process_optional_fields(line_item[:optional_fields])
        end
        normalize_subscription_line_item_quantity!(line_item)
        normalize_subscription_end_dates!(line_item)
        line_item
      end
      @invoice.line_items_data = processed_items

      clean_params.delete(:line_items_attributes)
    end

    # Handle payment terms JSON edit
    if params[:payment_terms_json_edit].present?
      @invoice.payment_terms = JSON.parse(params[:payment_terms_json_edit]) rescue {}
      clean_params.delete(:payment_terms_json_edit)
    end

    # Handle price adjustments JSON edit
    if params[:price_adjustments_json_edit].present?
      parsed_adj = JSON.parse(params[:price_adjustments_json_edit]) rescue []
      clean_params[:price_adjustments] = parsed_adj if parsed_adj.present? || clean_params[:price_adjustments].blank?
      clean_params.delete(:price_adjustments_json_edit)
    end

    # Handle new attachments
    if params[:invoice][:attachments].present?
      params[:invoice][:attachments].each do |attachment|
        @invoice.attachments.attach(attachment)
      end
    end

    if @invoice.update(clean_params)
      if params[:commit_action] == "send"
        @invoice.update(status: "sent")
        ActivityLogger.log_invoice_sent(@invoice, current_user)

        recipient_user = Company.find_by(id: @invoice.recipient_company_id)&.user

        if recipient_user
          duplicated_invoice = @invoice.dup
          duplicated_invoice.assign_attributes(
            user_id: recipient_user.id,
            sale_from_id: @invoice.user.company&.id || @invoice.user.companies.first&.id,
            status: "pending",
            invoice_type: "purchase"
          )

          # For credit notes, we need to find the recipient's version of the original invoice
          if @invoice.credit_note?
            original_purchase_invoice = Invoice.find_by(
              user_id: recipient_user.id,
              invoice_number: @invoice.invoice_number,
              invoice_type: "purchase",
              sale_from_id: duplicated_invoice.sale_from_id,
              invoice_category: "standard"
            )
            duplicated_invoice.credit_note_original_invoice_id = original_purchase_invoice&.id
          end

          if duplicated_invoice.save
            ActivityLogger.log_invoice_created(duplicated_invoice, current_user)
            ActivityLogger.log_invoice_sent(duplicated_invoice, current_user)
            unless duplicated_invoice.recurring_sub_invoice?
              @invoice.attachments.each do |attachment|
                duplicated_invoice.attachments.attach(
                  io: StringIO.new(attachment.download),
                  filename: attachment.filename.to_s,
                  content_type: attachment.content_type
                )
              end
            end
          end

          if @invoice.credit_note?
            original_invoice = @invoice.original_invoice
            InvoiceMailer.credit_note_created(@invoice, original_invoice).deliver_later
            NotificationService.notify_credit_note_created(duplicated_invoice, original_purchase_invoice || original_invoice, recipient_user, current_user)
          elsif @invoice.quote?
            InvoiceMailer.quote_sent(duplicated_invoice, recipient_user).deliver_later
            NotificationService.notify_invoice_sent(duplicated_invoice, recipient_user, current_user)
          else
            InvoiceMailer.invoice_sent(duplicated_invoice, recipient_user).deliver_later
            NotificationService.notify_invoice_sent(duplicated_invoice, recipient_user, current_user)
          end
        end

        category_name = @invoice.standard? ? "Invoice" : @invoice.invoice_category.humanize
        redirect_to invoice_path(@invoice), notice: "#{category_name} sent successfully."
      else
        ActivityLogger.log_invoice_updated(@invoice, current_user, previous_grand_total: previous_grand_total, previous_status: previous_status)
        redirect_to invoice_path(@invoice), notice: "Invoice updated successfully."
      end
    else
      set_form_resources
      respond_to do |format|
        format.turbo_stream do
          messages = @invoice.errors.full_messages
          html = if messages.size > 1
                   "<ol class='mb-0 ps-3'>#{messages.map { |m| "<li>#{m}</li>" }.join}</ol>"
                 else
                   "<span>#{messages.first}</span>"
                 end
          render turbo_stream: turbo_stream.append("main_content_div", %(
            <div class="custom_tfh_alert alert alert-dismissible show d-flex align-items-start" role="alert">
              <i class="fa-solid fa-circle-exclamation me-2 mt-1 alert_text_danger"></i>
              <div>#{html}</div>
            </div>
          ))
        end
        format.html do
          flash.now[:alert] = @invoice.errors.full_messages.join("<br />") if @invoice.errors.any?
          render :edit, status: :unprocessable_entity
        end
      end
    end
  end


  def create_and_send
    clean_params = invoice_params.deep_dup
    clean_params.delete(:line_items_attributes)

    # Normalize JSON fields
    normalize_json_fields!(clean_params)

    @invoice = current_user.invoices.build(clean_params)
    @invoice.invoice_type ||= "sale"
    @invoice.status = "sent"

    if params[:invoice][:line_items_attributes].present?
      processed_items = params[:invoice][:line_items_attributes].values.map do |line_item|
        line_item[:optional_fields] = process_optional_fields(line_item[:optional_fields]) if line_item[:optional_fields].present?
        normalize_subscription_end_dates!(line_item)
        line_item
      end
      @invoice.line_items_data = processed_items
    end

    if @invoice.save
      ActivityLogger.log_invoice_created(@invoice, current_user)
      ActivityLogger.log_invoice_sent(@invoice, current_user)
      recipient_company_id = @invoice.recipient_company_id
      recipient_user = Company.find_by(id: recipient_company_id)&.user

      unless recipient_user
        redirect_to invoice_path(@invoice), alert: "Recipient user not found." and return
      end

      duplicated_invoice = @invoice.dup
      duplicated_invoice.assign_attributes(
        user_id: recipient_user.id,
        sale_from_id: @invoice.user.company&.id || @invoice.user.companies.first&.id,
        status: "pending",
        invoice_type: "purchase"
      )
      
      # For credit notes, we need to find the recipient's version of the original invoice
      if @invoice.credit_note?
        original_purchase_invoice = Invoice.find_by(
          user_id: recipient_user.id,
          invoice_number: @invoice.invoice_number,
          invoice_type: "purchase",
          sale_from_id: duplicated_invoice.sale_from_id,
          invoice_category: "standard"
        )
        duplicated_invoice.credit_note_original_invoice_id = original_purchase_invoice&.id
      end

      if duplicated_invoice.save
        ActivityLogger.log_invoice_created(duplicated_invoice, current_user)
        ActivityLogger.log_invoice_sent(duplicated_invoice, current_user)
        unless duplicated_invoice.recurring_sub_invoice?
          @invoice.attachments.each do |attachment|
            duplicated_invoice.attachments.attach(
              io: StringIO.new(attachment.download),
              filename: attachment.filename.to_s,
              content_type: attachment.content_type
            )
          end
        end

        if @invoice.credit_note?
          original_invoice = @invoice.original_invoice
          InvoiceMailer.credit_note_created(@invoice, original_invoice).deliver_later
          NotificationService.notify_credit_note_created(duplicated_invoice, original_purchase_invoice || original_invoice, recipient_user, current_user)
        elsif @invoice.quote?
          InvoiceMailer.quote_sent(duplicated_invoice, recipient_user).deliver_later
          NotificationService.notify_invoice_sent(duplicated_invoice, recipient_user, current_user)
        else
          InvoiceMailer.invoice_sent(duplicated_invoice, recipient_user).deliver_later
          NotificationService.notify_invoice_sent(duplicated_invoice, recipient_user, current_user)
        end

        category_name = @invoice.standard? ? "Invoice" : @invoice.invoice_category.humanize
        redirect_to invoices_path, notice: "#{category_name} sent successfully"
      else
        redirect_to invoices_path, alert: "Invoice created, but failed to send to recipient."
      end
    else
      set_form_resources
      respond_to do |format|
        format.turbo_stream do
          messages = @invoice.errors.full_messages
          html = if messages.size > 1
                   "<ol class='mb-0 ps-3'>#{messages.map { |m| "<li>#{m}</li>" }.join}</ol>"
                 else
                   "<span>#{messages.first}</span>"
                 end
          render turbo_stream: turbo_stream.append("main_content_div", %(
            <div class="custom_tfh_alert alert alert-dismissible show d-flex align-items-start" role="alert">
              <i class="fa-solid fa-circle-exclamation me-2 mt-1 alert_text_danger"></i>
              <div>#{html}</div>
            </div>
          ))
        end
        format.html do
          flash.now[:alert] = @invoice.errors.full_messages.join("<br />") if @invoice.errors.any?
          render :new, status: :unprocessable_entity
        end
      end
    end
  end



  def destroy
    @invoice = Invoice.find(params[:id])
    @invoice.destroy
    redirect_to invoices_path(tab: params[:tab]), status: :see_other, notice: "Invoice deleted successfully."
  end

  def duplicate_as_purchase
    original = current_user.invoices.find(params[:id])

    clean_params = invoice_params.deep_dup
    clean_params.delete(:attachments)

    # Normalize JSON fields
    normalize_json_fields!(clean_params)

    # Process line items
    if clean_params[:line_items_attributes].present?
      processed_items = clean_params[:line_items_attributes].values.map do |line_item|
        if line_item[:optional_fields].present?
          line_item[:optional_fields] = process_optional_fields(line_item[:optional_fields])
        end
        normalize_subscription_end_dates!(line_item)
        line_item
      end
      original.line_items_data = processed_items
      clean_params.delete(:line_items_attributes)
    end

    # Handle payment terms JSON edit
    if params[:payment_terms_json_edit].present?
      original.payment_terms = JSON.parse(params[:payment_terms_json_edit]) rescue {}
      clean_params.delete(:payment_terms_json_edit)
    end

    # Handle attachments
    if params[:invoice][:attachments].present?
      params[:invoice][:attachments].each do |attachment|
        original.attachments.attach(attachment)
      end
    end

    if original.update(clean_params)
      recipient_company_id = original.recipient_company_id
      recipient_user = Company.find_by(id: recipient_company_id)&.user

      unless recipient_user
        redirect_to invoice_path(original), alert: "Recipient user not found." and return
      end

      duplicated_invoice = original.dup
      duplicated_invoice.assign_attributes(
        user_id: recipient_user.id,
        sale_from_id: original.user.company&.id || original.user.companies.first&.id,
        status: "pending",
        invoice_type: "purchase"
      )
      
      # For credit notes, we need to find the recipient's version of the original invoice
      if original.credit_note?
        original_purchase_invoice = Invoice.find_by(
          user_id: recipient_user.id,
          invoice_number: original.invoice_number,
          invoice_type: "purchase",
          sale_from_id: duplicated_invoice.sale_from_id,
          invoice_category: "standard"
        )
        duplicated_invoice.credit_note_original_invoice_id = original_purchase_invoice&.id
      end

      if duplicated_invoice.save
        # Mark both as sent
        duplicated_invoice.update(status: "sent")
        original.update(status: "sent")

        ActivityLogger.log_invoice_created(duplicated_invoice, current_user)
        ActivityLogger.log_invoice_sent(duplicated_invoice, current_user)
        ActivityLogger.log_invoice_sent(original, current_user)

        InvoiceMailer.invoice_sent(duplicated_invoice, recipient_user).deliver_later
        category_name = original.standard? ? "Invoice" : original.invoice_category.humanize
        redirect_to invoice_path(original), notice: "#{category_name} sent successfully."
      else
        redirect_to invoices_path, alert: "Failed to duplicate invoice."
      end
    else
      @invoice = original # Ensure @invoice is set for the edit view
      set_form_resources
      respond_to do |format|
        format.turbo_stream do
          messages = original.errors.full_messages
          html = if messages.size > 1
                   "<ol class='mb-0 ps-3'>#{messages.map { |m| "<li>#{m}</li>" }.join}</ol>"
                 else
                   "<span>#{messages.first}</span>"
                 end
          render turbo_stream: turbo_stream.append("main_content_div", %(
            <div class="custom_tfh_alert alert alert-dismissible show d-flex align-items-start" role="alert">
              <i class="fa-solid fa-circle-exclamation me-2 mt-1 alert_text_danger"></i>
              <div>#{html}</div>
            </div>
          ))
        end
        format.html do
          flash.now[:alert] = original.errors.full_messages.join("<br />") if original.errors.any?
          render :edit, status: :unprocessable_entity
        end
      end
    end
  end

  def approve
    invoice = current_user.invoices.find(params[:id])
    if invoice.has_associated_credit_note?
      redirect_to invoices_path(tab: params[:tab] || "purchase-invoices"), alert: "Cannot approve an invoice with an associated credit note."
      return
    end

    prev_status = invoice.status
    if invoice.update(status: "approved")
      ActivityLogger.log_invoice_status_changed(invoice, current_user, prev_status, "approved")
      update_original_sale_status(invoice, "approved")
      # For purchase invoices, the actual sender is associated with sale_from company
      # For sale invoices, the sender is the invoice owner (but approval shouldn't happen on sale)
      sender_user = invoice.invoice_type == "purchase" && invoice.sale_from ? invoice.sale_from.user : invoice.user
      if invoice.quote?
        InvoiceMailer.quote_approved(invoice, sender_user, current_user).deliver_later
        NotificationService.notify_invoice_approved(invoice, sender_user, current_user)
      else
        InvoiceMailer.invoice_approved(invoice, sender_user, current_user).deliver_later
        NotificationService.notify_invoice_approved(invoice, sender_user, current_user)
      end
      redirect_to invoices_path(tab: params[:tab] || "purchase-invoices"), status: :see_other, notice: "Invoice approved."
    else
      redirect_to invoices_path(tab: params[:tab] || "purchase-invoices"), status: :see_other, alert: "Failed to approve invoice."
    end
  end

  def reject
    invoice = current_user.invoices.find(params[:id])
    if invoice.has_associated_credit_note?
      redirect_to invoices_path(tab: params[:tab] || "purchase-invoices"), status: :see_other, alert: "Cannot reject an invoice with an associated credit note."
      return
    end

    prev_status = invoice.status
    if invoice.update(status: "rejected")
      ActivityLogger.log_invoice_status_changed(invoice, current_user, prev_status, "rejected")
      update_original_sale_status(invoice, "rejected")
      # For purchase invoices, the actual sender is associated with sale_from company
      # For sale invoices, the sender is the invoice owner (but rejection shouldn't happen on sale)
      sender_user = invoice.invoice_type == "purchase" && invoice.sale_from ? invoice.sale_from.user : invoice.user
      if invoice.quote?
        InvoiceMailer.quote_rejected(invoice, sender_user, current_user).deliver_later
        NotificationService.notify_invoice_rejected(invoice, sender_user, current_user)
      else
        InvoiceMailer.invoice_rejected(invoice, sender_user, current_user).deliver_later
        NotificationService.notify_invoice_rejected(invoice, sender_user, current_user)
      end
      redirect_to invoices_path(tab: params[:tab] || "purchase-invoices"), status: :see_other, notice: "Invoice rejected."
    else
      redirect_to invoices_path(tab: params[:tab] || "purchase-invoices"), status: :see_other, alert: "Failed to reject invoice."
    end
  end

  def archive
    invoice = current_user.invoices.find(params[:id])
    if invoice.has_associated_credit_note?
      tab = params[:tab] || (invoice.invoice_type == "purchase" ? "purchase-invoices" : "sales-invoices")
      redirect_to invoices_path(tab: tab), status: :see_other, alert: "Cannot archive an invoice with an associated credit note."
      return
    end
    was_archived = invoice.archived?
    invoice.update(archived: true)
    ActivityLogger.log_archived(invoice, current_user)
    tab = params[:tab] || (invoice.invoice_type == "purchase" ? "purchase-invoices" : "sales-invoices")
    if !was_archived && invoice.archived?
      set_undo_flash(action: "invoice_archive", data: { id: invoice.id }, return_to: invoices_path(tab: tab))
    end
    redirect_to invoices_path(tab: tab), status: :see_other, notice: "Invoice archived."
  end

  def unarchive
    invoice = current_user.invoices.find(params[:id])
    if invoice.has_associated_credit_note?
      tab = params[:tab] || (invoice.invoice_type == "purchase" ? "purchase-invoices" : "sales-invoices")
      redirect_to invoices_path(tab: tab), status: :see_other, alert: "Cannot unarchive an invoice with an associated credit note."
      return
    end
    was_archived = invoice.archived?
    invoice.update(archived: false)
    ActivityLogger.log_unarchived(invoice, current_user)
    tab = params[:tab] || (invoice.invoice_type == "purchase" ? "purchase-invoices" : "sales-invoices")
    if was_archived && !invoice.archived?
      set_undo_flash(action: "invoice_unarchive", data: { id: invoice.id }, return_to: invoices_path(tab: tab))
    end
    redirect_to invoices_path(tab: tab), status: :see_other, notice: "Invoice unarchived."
  end

  def mark_as_paid
    invoice = current_user.invoices.find(params[:id])
    if invoice.invoice_type != "sale"
      tab = params[:tab] || (invoice.invoice_type == "purchase" ? "purchase-invoices" : "sales-invoices")
      redirect_to invoices_path(tab: tab), status: :see_other, alert: "Receiver of invoice cannot mark invoice as paid. Only the issuer can mark it as paid."
      return
    end

    if invoice.has_associated_credit_note?
      tab = params[:tab] || "sales-invoices"
      redirect_to invoices_path(tab: tab), status: :see_other, alert: "Cannot mark as paid an invoice with an associated credit note."
      return
    end

    if invoice.update(status: "paid")
      sale_company_id = invoice.user.company&.id || invoice.user.companies.first&.id
      purchase_invoice = Invoice.find_by(
        invoice_number: invoice.invoice_number,
        invoice_type: "purchase",
        invoice_category: invoice.invoice_category,
        sale_from_id: sale_company_id,
        recipient_company_id: invoice.recipient_company_id
      )
      purchase_invoice&.update(status: "paid")

      ActivityLogger.log_invoice_paid(invoice, current_user)
      ActivityLogger.log_invoice_paid(purchase_invoice, current_user) if purchase_invoice

      # Notify counterparty of payment
      counterparty = invoice.recipient_company&.user
      NotificationService.notify_invoice_paid(invoice, counterparty, current_user) if counterparty

      tab = params[:tab] || "sales-invoices"
      category_name = invoice.standard? ? "Invoice" : invoice.invoice_category.humanize
      redirect_to invoices_path(tab: tab), status: :see_other, notice: "#{category_name} marked as paid."
    else
      tab = params[:tab] || "sales-invoices"
      redirect_to invoices_path(tab: tab), status: :see_other, alert: "Failed to update invoice."
    end
  end

  def record_payment
    invoice = current_user.invoices.find(params[:id])
    if invoice.invoice_type != "sale"
      tab = params[:tab] || "sales-invoices"
      redirect_back fallback_location: invoices_path(tab: tab), status: :see_other,
                    alert: "Receiver of invoice cannot log payments. Only the issuer can log payments."
      return
    end

    if invoice.has_associated_credit_note?
      tab = params[:tab] || "sales-invoices"
      redirect_back fallback_location: invoices_path(tab: tab), status: :see_other,
                    alert: "Cannot log payments on an invoice with an associated credit note."
      return
    end

    if invoice.status == "draft" || invoice.quote?
      tab = params[:tab] || "sales-invoices"
      redirect_back fallback_location: invoices_path(tab: tab), status: :see_other,
                    alert: "Draft invoices and quotes cannot receive payments."
      return
    end

    payment_params = params.require(:payment).permit(:payment_method, :reference_number, :payment_date, :amount, :notes)
    payment = invoice.payments.build(payment_params)
    payment.user = current_user

    ActiveRecord::Base.transaction do
      if payment.save
        new_total_paid = invoice.payments.sum(:amount).to_f
        is_fully_paid = (new_total_paid >= invoice.grand_total - 0.001)
        new_status = is_fully_paid ? "paid" : "partially_paid"
        invoice.update!(status: new_status)

        # Synchronize counterpart purchase invoice
        sale_company_id = invoice.user.company&.id || invoice.user.companies.first&.id
        purchase_invoice = Invoice.find_by(
          invoice_number: invoice.invoice_number,
          invoice_type: "purchase",
          invoice_category: invoice.invoice_category,
          sale_from_id: sale_company_id,
          recipient_company_id: invoice.recipient_company_id
        )
        if purchase_invoice
          purchase_invoice.update!(status: new_status)
          counter_payment = purchase_invoice.payments.build(
            payment_method: payment.payment_method,
            reference_number: payment.reference_number,
            payment_date: payment.payment_date,
            amount: payment.amount,
            notes: payment.notes
          )
          counter_payment.user = purchase_invoice.user
          counter_payment.save(validate: false)
          ActivityLogger.log_invoice_payment_recorded(purchase_invoice, current_user, payment)
        end

        ActivityLogger.log_invoice_payment_recorded(invoice, current_user, payment)

        counterparty = invoice.recipient_company&.user
        if counterparty
          if is_fully_paid
            NotificationService.notify_invoice_paid(invoice, counterparty, current_user)
          else
            NotificationService.notify_invoice_partially_paid(invoice, counterparty, current_user, payment)
          end
        end

        tab = params[:tab] || "sales-invoices"
        status_label = is_fully_paid ? "Paid" : "Partially Paid"
        target_path = params[:redirect_url].presence || (params[:from_show] == "true" ? invoice_path(invoice, tab: tab) : invoices_path(tab: tab))
        redirect_to target_path, status: :see_other,
                    notice: "Payment of #{payment.formatted_amount} recorded via #{payment.payment_method}. Invoice marked as #{status_label}."
      else
        tab = params[:tab] || "sales-invoices"
        target_path = params[:redirect_url].presence || (params[:from_show] == "true" ? invoice_path(invoice, tab: tab) : invoices_path(tab: tab))
        redirect_to target_path, status: :see_other,
                    alert: "Failed to record payment: #{payment.errors.full_messages.join(', ')}"
      end
    end
  end

  def mark_as_partially_paid
    if params[:payment].present?
      record_payment
    else
      invoice = current_user.invoices.find(params[:id])
      tab = params[:tab] || "sales-invoices"
      redirect_to invoice_path(invoice, tab: tab, open_payment_modal: true), status: :see_other
    end
  end

  def eligible_invoices
    recipient_id = params[:recipient_company_id]
    invoice_type = params[:invoice_type] || 'sale'

    # Filter by user's invoices, category standard, and specified type/recipient
    invoices = current_user.invoices.standard
      .where(invoice_type: invoice_type)
      .where(recipient_company_id: recipient_id)
      .where.not(status: ['draft', 'rejected'])
      .order(issue_date: :desc)
      .limit(50)

    render json: invoices.map { |inv| { id: inv.id, invoice_number: inv.invoice_number, currency: inv.currency } }
  end

  # Bulk actions handler for invoices: archive, unarchive, destroy, and status updates
  def bulk_action
    action_type = Array(params[:bulk_action]).last.to_s
    invoice_ids = Array(params[:invoice_ids]).map(&:to_i).reject(&:zero?)
    tab = params[:tab].presence || "sales-invoices"

    if invoice_ids.empty?
      redirect_to invoices_path(tab: tab), status: :see_other, alert: "No invoices selected."
      return
    end

    # Authorization: strictly scope to current_user
    invoices = current_user.invoices.where(id: invoice_ids)

    if invoices.empty?
      redirect_to invoices_path(tab: tab), status: :see_other, alert: "No authorized invoices found to perform this action."
      return
    end

    case action_type
    when "archive"
      archived_count = 0
      skipped_count = 0
      changed_ids = []
      invoices.each do |inv|
        was_archived = inv.archived?
        if inv.has_associated_credit_note?
          skipped_count += 1
        elsif inv.update(archived: true)
          archived_count += 1
          changed_ids << inv.id unless was_archived
          ActivityLogger.log_archived(inv, current_user)
        else
          skipped_count += 1
        end
      end

      if changed_ids.any? && changed_ids.size <= UndoActionService::MAX_BULK_IDS
        set_undo_flash(action: "invoices_bulk_archive", data: { ids: changed_ids }, return_to: invoices_path(tab: tab))
      end

      if archived_count > 0 && skipped_count > 0
        redirect_to invoices_path(tab: tab), status: :see_other,
                    notice: "Successfully archived #{archived_count} #{'invoice'.pluralize(archived_count)}. #{skipped_count} skipped due to associated credit notes or errors."
      elsif archived_count > 0
        redirect_to invoices_path(tab: tab), status: :see_other,
                    notice: "Successfully archived #{archived_count} #{'invoice'.pluralize(archived_count)}."
      else
        redirect_to invoices_path(tab: tab), status: :see_other,
                    alert: "Could not archive selected invoices (e.g., associated credit notes present)."
      end

    when "unarchive"
      unarchived_count = 0
      skipped_count = 0
      changed_ids = []
      invoices.each do |inv|
        was_archived = inv.archived?
        if inv.has_associated_credit_note?
          skipped_count += 1
        elsif inv.update(archived: false)
          unarchived_count += 1
          changed_ids << inv.id if was_archived
          ActivityLogger.log_unarchived(inv, current_user)
        else
          skipped_count += 1
        end
      end

      if changed_ids.any? && changed_ids.size <= UndoActionService::MAX_BULK_IDS
        set_undo_flash(action: "invoices_bulk_unarchive", data: { ids: changed_ids }, return_to: invoices_path(tab: tab))
      end

      if unarchived_count > 0 && skipped_count > 0
        redirect_to invoices_path(tab: tab), status: :see_other,
                    notice: "Successfully unarchived #{unarchived_count} #{'invoice'.pluralize(unarchived_count)}. #{skipped_count} skipped due to associated credit notes."
      elsif unarchived_count > 0
        redirect_to invoices_path(tab: tab), status: :see_other,
                    notice: "Successfully unarchived #{unarchived_count} #{'invoice'.pluralize(unarchived_count)}."
      else
        redirect_to invoices_path(tab: tab), status: :see_other,
                    alert: "Could not unarchive selected invoices (e.g., associated credit notes present)."
      end

    when "destroy"
      deleted_count = 0
      skipped_count = 0
      invoices.each do |inv|
        # Mirror row Actions dropdown: Delete is only offered for drafts
        if inv.status != "draft" || inv.credit_notes.exists? || inv.recurring_sub_invoices.exists?
          skipped_count += 1
        else
          begin
            if inv.destroy
              deleted_count += 1
            else
              skipped_count += 1
            end
          rescue StandardError => e
            Rails.logger.error("Failed to delete invoice #{inv.id}: #{e.message}")
            skipped_count += 1
          end
        end
      end

      if deleted_count > 0 && skipped_count > 0
        redirect_to invoices_path(tab: tab), status: :see_other,
                    notice: "Successfully deleted #{deleted_count} #{'invoice'.pluralize(deleted_count)}. #{skipped_count} skipped due to dependencies."
      elsif deleted_count > 0
        redirect_to invoices_path(tab: tab), status: :see_other,
                    notice: "Successfully deleted #{deleted_count} #{'invoice'.pluralize(deleted_count)}."
      else
        redirect_to invoices_path(tab: tab), status: :see_other,
                    alert: "Could not delete the selected invoices because of associated records or restrictions."
      end

    when "mark_paid", "mark_approved", "mark_rejected", "mark_sent", "mark_draft"
      target_status = case action_type
                      when "mark_paid" then "paid"
                      when "mark_approved" then "approved"
                      when "mark_rejected" then "rejected"
                      when "mark_sent" then "sent"
                      when "mark_draft" then "draft"
                      end

      updated_count = 0
      skipped_count = 0
      changed_status_entries = []

      invoices.each do |inv|
        # Associated credit note prevents changing status to paid/approved/rejected
        if %w[paid approved rejected].include?(target_status) && inv.has_associated_credit_note?
          skipped_count += 1
          next
        end

        # Paid status: only issuer/seller can mark as paid; quotes cannot be paid
        if target_status == "paid" && (inv.invoice_type != "sale" || inv.quote? || !%w[approved sent partially_paid].include?(inv.status))
          skipped_count += 1
          next
        end

        # Approved / Rejected status: only recipient/buyer of pending purchase invoices can approve or reject
        if %w[approved rejected].include?(target_status) && (inv.invoice_type != "purchase" || inv.status != "pending")
          skipped_count += 1
          next
        end

        prev_status = inv.status
        if inv.update(status: target_status)
          updated_count += 1
          if %w[mark_sent mark_draft].include?(action_type) && prev_status != target_status
            changed_status_entries << [inv.id, prev_status]
          end

          if target_status == "paid"
            sale_company_id = inv.user.company&.id || inv.user.companies.first&.id
            purchase_invoice = Invoice.find_by(
              invoice_number: inv.invoice_number,
              invoice_type: "purchase",
              invoice_category: inv.invoice_category,
              sale_from_id: sale_company_id,
              recipient_company_id: inv.recipient_company_id
            )
            purchase_invoice&.update(status: "paid")
            ActivityLogger.log_invoice_paid(inv, current_user)
            ActivityLogger.log_invoice_paid(purchase_invoice, current_user) if purchase_invoice
            counterparty = inv.recipient_company&.user
            NotificationService.notify_invoice_paid(inv, counterparty, current_user) if counterparty
          else
            ActivityLogger.log_invoice_status_changed(inv, current_user, prev_status, target_status)
          end
          if target_status == "approved"
            update_original_sale_status(inv, "approved")
            sender_user = inv.invoice_type == "purchase" && inv.sale_from ? inv.sale_from.user : inv.user
            if inv.quote?
              InvoiceMailer.quote_approved(inv, sender_user, current_user).deliver_later rescue nil
              NotificationService.notify_invoice_approved(inv, sender_user, current_user) rescue nil
            else
              InvoiceMailer.invoice_approved(inv, sender_user, current_user).deliver_later rescue nil
              NotificationService.notify_invoice_approved(inv, sender_user, current_user) rescue nil
            end
          elsif target_status == "rejected"
            update_original_sale_status(inv, "rejected")
            sender_user = inv.invoice_type == "purchase" && inv.sale_from ? inv.sale_from.user : inv.user
            if inv.quote?
              InvoiceMailer.quote_rejected(inv, sender_user, current_user).deliver_later rescue nil
              NotificationService.notify_invoice_rejected(inv, sender_user, current_user) rescue nil
            else
              InvoiceMailer.invoice_rejected(inv, sender_user, current_user).deliver_later rescue nil
              NotificationService.notify_invoice_rejected(inv, sender_user, current_user) rescue nil
            end
          end
        else
          skipped_count += 1
        end
      end

      if changed_status_entries.any? && changed_status_entries.size <= UndoActionService::MAX_BULK_IDS
        set_undo_flash(action: "invoices_bulk_status", data: { entries: changed_status_entries }, return_to: invoices_path(tab: tab))
      end

      status_label = target_status.capitalize
      if updated_count > 0 && skipped_count > 0
        redirect_to invoices_path(tab: tab), status: :see_other,
                    notice: "Successfully updated #{updated_count} #{'invoice'.pluralize(updated_count)} to #{status_label}. #{skipped_count} skipped due to restrictions."
      elsif updated_count > 0
        redirect_to invoices_path(tab: tab), status: :see_other,
                    notice: "Successfully updated #{updated_count} #{'invoice'.pluralize(updated_count)} to #{status_label}."
      else
        redirect_to invoices_path(tab: tab), status: :see_other,
                    alert: "Could not update the status of the selected invoices."
      end

    else
      redirect_to invoices_path(tab: tab), status: :see_other, alert: "Invalid bulk action."
    end
  end

  private

  def build_invoice_trends(relation)
    statuses = %w[total draft sent partially_paid paid pending]
    trends = {}

    six_months_ago = 5.months.ago.beginning_of_month.to_date
    month_counts = relation.unscope(:order)
      .where("issue_date >= ?", six_months_ago)
      .group(Arel.sql("DATE_TRUNC('month', issue_date)"), :status)
      .count

    6.times.reverse_each do |i|
      month_date  = i.months.ago.beginning_of_month.to_date
      label       = month_date.strftime("%b")

      month_status_counts = {}
      total_count = 0

      month_counts.each do |(trunc_date, status), count|
        parsed_date = trunc_date.is_a?(Date) ? trunc_date : (trunc_date.is_a?(Time) ? trunc_date.to_date : Date.parse(trunc_date.to_s))
        if parsed_date.year == month_date.year && parsed_date.month == month_date.month
          month_status_counts[status.to_s] = (month_status_counts[status.to_s] || 0) + count
          total_count += count
        end
      end

      statuses.each do |status|
        count = (status == "total") ? total_count : (month_status_counts[status] || 0)
        trends[status] ||= []
        trends[status] << { month: label, count: count }
      end
    end

    trends
  end

  def build_invoice_stats(relation, current_range, last_range)
    statuses = %w[draft sent partially_paid paid pending]
    stats = {}

    relation_unscoped = relation.unscope(:order)

    overall_counts = relation_unscoped.group(:status).count
    current_counts = relation_unscoped.where(issue_date: current_range).group(:status).count
    last_counts    = relation_unscoped.where(issue_date: last_range).group(:status).count

    (["total"] + statuses).each do |status|
      if status == "total"
        overall = overall_counts.values.sum
        current = current_counts.values.sum
        last    = last_counts.values.sum
      else
        overall = overall_counts[status] || 0
        current = current_counts[status] || 0
        last    = last_counts[status] || 0
      end

      percent_change =
        if last.zero?
          current.positive? ? 100.0 : 0.0
        else
          (((current - last).to_f / last) * 100).round(1)
        end

      stats[status] = {
        "overall"        => overall,
        "current"        => current,
        "last"           => last,
        "percent_change" => percent_change
      }
    end

    stats
  end

  def process_optional_fields(fields)
    grouped = {}
    fields.each do |flat_key, data|
      next unless flat_key.include?(".")
      parts = flat_key.split(".")
      group_key = parts[0]
      field_key = parts[1..].join(".")

      grouped[group_key] ||= {}
      grouped[group_key][field_key] = data
    end
    grouped
  end

  def normalize_subscription_line_item_quantity!(line_item)
    return line_item unless line_item.is_a?(Hash)

    optional_fields = line_item[:optional_fields] || line_item['optional_fields']
    return line_item unless optional_fields.is_a?(Hash)

    subscription = optional_fields['subscription']
    return line_item unless subscription.is_a?(Hash)

    line_item
  end

  def normalize_subscription_end_dates!(line_item)
    return line_item unless line_item.is_a?(ActionController::Parameters) || line_item.is_a?(Hash)
    
    optional_fields = line_item[:optional_fields] || line_item['optional_fields']
    return line_item unless optional_fields.present?

    subscription = optional_fields[:subscription] || optional_fields['subscription']
    return line_item unless subscription.present?

    billing_cycle_key = subscription.keys.find { |k| k.to_s.include?('billing_cycle') }
    billing_cycle = subscription[billing_cycle_key] if billing_cycle_key

    start_date_key = subscription.keys.find { |k| k.to_s.include?('start_date') }
    start_date = subscription[start_date_key] if start_date_key
    
    return line_item if billing_cycle.blank? || start_date.blank?

    expected_end_date = calculate_expected_end_date(start_date, billing_cycle)
    return line_item unless expected_end_date

    end_date_key = subscription.keys.find { |k| k.to_s.include?('end_date') && !k.to_s.include?('overall') } || 'end_date'
    current_end_date = subscription[end_date_key]

    if current_end_date.blank?
      subscription[end_date_key] = expected_end_date
    end
    
    line_item
  end

  def calculate_expected_end_date(start_date_str, billing_cycle)
    return nil if start_date_str.blank? || billing_cycle.blank?

    start_date = if start_date_str.is_a?(Date)
                   start_date_str
                 else
                   Date.parse(start_date_str) rescue nil
                 end
    return nil unless start_date

    months = case billing_cycle.to_s
             when 'monthly' then 1
             when 'quarterly' then 3
             when 'annual' then 12
             else nil
             end
    return nil unless months

    (start_date >> months).strftime('%Y-%m-%d')
  end

  def normalize_json_fields!(clean_params)
    %w[payment_terms price_adjustments invoice_info total].each do |field|
      next unless clean_params.key?(field)

      raw = clean_params[field]

      clean_params[field] =
        case raw
        when String
          begin
            JSON.parse(raw.gsub(/=>/, ':'))
          rescue JSON::ParserError
            Rails.logger.warn "Invalid JSON for #{field}: #{raw.inspect}"
            field == 'price_adjustments' ? [] : {}
          end
        when Hash, ActionController::Parameters
          raw.to_unsafe_h
        else
          raw
        end
    end
  end

  def update_original_sale_status(purchase_invoice, status)
    return unless purchase_invoice.sale_from_id.present? && purchase_invoice.recipient_company_id.present?
    
    sender_company = Company.find_by(id: purchase_invoice.sale_from_id)
    return unless sender_company

    possible_user_ids = [sender_company.user_id, *User.where(company_id: sender_company.id).pluck(:id)].compact.uniq

    original_sale_invoice = Invoice.find_by(
      invoice_number: purchase_invoice.invoice_number,
      invoice_type: "sale",
      invoice_category: purchase_invoice.invoice_category,
      user_id: possible_user_ids,
      recipient_company_id: purchase_invoice.recipient_company_id
    )

    original_sale_invoice ||= Invoice.where(
      invoice_number: purchase_invoice.invoice_number,
      invoice_type: "sale",
      invoice_category: purchase_invoice.invoice_category,
      recipient_company_id: purchase_invoice.recipient_company_id
    ).find do |inv|
      inv.user&.company_id == purchase_invoice.sale_from_id || inv.user&.companies&.exists?(id: purchase_invoice.sale_from_id)
    end

    if original_sale_invoice
      prev_status = original_sale_invoice.status
      if original_sale_invoice.update(status: status)
        ActivityLogger.log_invoice_status_changed(original_sale_invoice, current_user, prev_status, status)
      end
    end
  end

  # Options for InvoiceDatatable based on request parameters
  def datatable_options
    {
      invoice_type: params[:invoice_type],
      archived: params[:archived] == 'true',
      quote: params[:quote] == 'true'
    }
  end

  def invoice_params
    permitted = params.require(:invoice).permit(
      :user_id,
      :recipient_company_id,
      :invoice_number,
      :issue_date,
      :currency,
      :recipient_note,
      :message,
      :footer_notes,
      :save_notes_for_future,
      :save_footer_notes_for_future,
      :save_payment_terms_for_future,
      :invoice_type,
      :invoice_category,
      :credit_note_original_invoice_id,

      # delivery details
      :delivery_details_postbox,
      :delivery_details_street,
      :delivery_details_number,
      :delivery_details_locality_name,
      :delivery_details_zip_code,
      :delivery_details_city,
      :delivery_details_country,
      :delivery_details_gln,
      :delivery_details_company_name,
      :delivery_details_tax_id,
      :delivery_details_tax_number,

      # location references
      :ship_from_location_id,
      :remit_to_location_id,
      :tax_representative_location_id,

      # JSON fields
      :line_items_data,
      :payment_terms,
      :price_adjustments,
      :invoice_info,
      :total,

      # attachments
      attachments: [],

      # nested line items
      line_items_attributes: [
        :item_id, :description, :quantity, :unit, :price, :tax, :total,
        { optional_fields: {} }
      ]
    )

    # Convert blank or zero location IDs to nil
    %i[ship_from_location_id remit_to_location_id tax_representative_location_id].each do |field|
      permitted[field] = nil if permitted[field].blank? || permitted[field].to_i.zero?
    end

    permitted
  end

  def next_invoice_number_suggestion(type = 'sale', category = 'standard')
    Invoice.next_invoice_number_for_user(current_user, type, category)
  end

  def set_form_resources
    @recipient_companies = current_user.connected_companies
    @locations_by_type = current_user.locations.group_by(&:location_type)
    # Memoize tax rates and units to avoid duplicate queries on form rerender
    @tax_rates = tax_rates_for_company
    @units = units_for_company
    
    if @invoice&.credit_note?
      @eligible_invoices = current_user.invoices.standard
        .where(invoice_type: @invoice.invoice_type || 'sale')
        .where.not(status: ['draft', 'rejected'])
        .order(issue_date: :desc)
      @eligible_invoices = @eligible_invoices.where(recipient_company_id: @invoice.recipient_company_id) if @invoice.recipient_company_id.present?

      # Ensure the currently associated original invoice is in the list
      if @invoice.credit_note_original_invoice_id.present?
        original = Invoice.find_by(id: @invoice.credit_note_original_invoice_id)
        if original && !@eligible_invoices.map(&:id).include?(original.id)
          @eligible_invoices = [original] + @eligible_invoices.to_a
        end
      end
    end
  end

  # Memoized helper for tax rates (cached per request)
  def tax_rates_for_company
    @tax_rates_cache ||= TaxRate.where(custom: false).or(TaxRate.where(company_id: current_user.company_id)).order(:rate).to_a
  end

  # Memoized helper for units (cached per request)
  def units_for_company
    @units_cache ||= Unit.where(company_id: current_user.company_id).or(Unit.where(custom: false)).order(:name).to_a
  end

  def store_invoice_back_url
    referrer_uri = parse_same_origin_url(request.referrer)

    if referrer_uri
      if same_invoice_path?(referrer_uri.path)
        if referrer_uri.path == "#{request.path}/edit"
          edit_back_uri = parse_same_origin_url(session[:invoice_edit_back_url])
          if edit_back_uri && !same_invoice_path?(edit_back_uri.path)
            session[:invoices_back_url] = session[:invoice_edit_back_url]
          end
        end
        return
      end

      session[:invoices_back_url] = if invoices_index_path?(referrer_uri.path)
                                      merge_invoice_tab_into_referrer(request.referrer, referrer_uri)
                                    else
                                      request.referrer
                                    end
      return
    end

    tab = explicit_invoice_tab
    subtab = explicit_invoice_subtab
    return if tab.blank? && subtab != "archived"

    stored_uri = parse_same_origin_url(session[:invoices_back_url])
    if stored_uri && invoices_index_path?(stored_uri.path)
      stored_query = URI.decode_www_form(stored_uri.query.to_s).to_h
      stored_tab = stored_query["tab"].presence || "sales-invoices"
      stored_subtab = stored_query["subtab"].to_s.downcase == "archived" ? "archived" : "active"

      tab_matches = tab.blank? || stored_tab == tab
      subtab_matches = (subtab == "archived" ? stored_subtab == "archived" : stored_subtab == "active")
      return if tab_matches && subtab_matches
    end

    session[:invoices_back_url] = build_invoices_tab_path(tab: tab, subtab: subtab)
  end

  def resolve_invoice_back_url
    stored = session[:invoices_back_url]
    if parse_same_origin_url(stored)
      stored
    else
      build_invoices_tab_path(tab: explicit_invoice_tab, subtab: explicit_invoice_subtab)
    end
  end

  def resolve_invoices_breadcrumb_url
    stored_uri = parse_same_origin_url(session[:invoices_back_url])
    if stored_uri && invoices_index_path?(stored_uri.path)
      stored_uri.query.present? ? "#{stored_uri.path}?#{stored_uri.query}" : stored_uri.path
    else
      build_invoices_tab_path(tab: explicit_invoice_tab, subtab: explicit_invoice_subtab)
    end
  end

  def resolve_current_invoice_tab_state
    if explicit_invoice_tab.present?
      return [explicit_invoice_tab, (explicit_invoice_subtab == "archived" ? "archived" : nil)]
    end

    stored_uri = parse_same_origin_url(session[:invoices_back_url])
    if stored_uri && invoices_index_path?(stored_uri.path)
      stored_query = URI.decode_www_form(stored_uri.query.to_s).to_h
      tab = VALID_INVOICE_TABS.include?(stored_query["tab"]) ? stored_query["tab"] : nil
      subtab = stored_query["subtab"].to_s.downcase == "archived" ? "archived" : nil
      return [tab, subtab]
    end

    [nil, nil]
  end

  def explicit_invoice_tab
    tab = params[:tab].to_s
    VALID_INVOICE_TABS.include?(tab) ? tab : nil
  end

  def explicit_invoice_subtab
    subtab = params[:subtab].to_s.downcase
    VALID_INVOICE_SUBTABS.include?(subtab) ? subtab : nil
  end

  def build_invoices_tab_path(tab: nil, subtab: nil)
    query = {}
    query[:tab] = tab if tab.present?
    query[:subtab] = "archived" if subtab == "archived"
    query.any? ? invoices_path(query) : invoices_path
  end

  def parse_same_origin_url(raw_url)
    raw = raw_url.to_s.strip
    return nil if raw.blank? || raw.start_with?("//")

    uri = URI.parse(raw)
    return nil if uri.scheme.present? && !%w[http https].include?(uri.scheme.downcase)
    return nil if uri.host.present? && uri.host.downcase != request.host.downcase

    path = uri.path.to_s
    return nil unless path.start_with?("/") && !path.start_with?("//")

    uri
  rescue URI::InvalidURIError
    nil
  end

  def invoices_index_path?(path)
    path == invoices_path || path == "#{invoices_path}/" || path == "/invoices/index"
  end

  def same_invoice_path?(path)
    path == request.path || path.start_with?("#{request.path}/")
  end

  def merge_invoice_tab_into_referrer(raw_referrer, referrer_uri)
    tab = explicit_invoice_tab
    subtab = explicit_invoice_subtab
    return raw_referrer if tab.blank? && subtab != "archived"

    pairs = URI.decode_www_form(referrer_uri.query.to_s)
    query_map = pairs.to_h
    modified = false

    if tab.present? && query_map["tab"] != tab
      if query_map.key?("tab")
        pairs.map! { |k, v| k == "tab" ? [k, tab] : [k, v] }
      else
        pairs << ["tab", tab]
      end
      modified = true
    end

    if subtab == "archived" && query_map["subtab"] != "archived"
      if query_map.key?("subtab")
        pairs.map! { |k, v| k == "subtab" ? [k, "archived"] : [k, v] }
      else
        pairs << ["subtab", "archived"]
      end
      modified = true
    end

    return raw_referrer unless modified

    merged_uri = referrer_uri.dup
    merged_uri.query = URI.encode_www_form(pairs)
    merged_uri.to_s
  end
end
