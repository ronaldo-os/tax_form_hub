# frozen_string_literal: true

# Handles server-side processing for Invoice DataTables
# Reduces initial page load by loading data via AJAX
#
class InvoiceDatatable < BaseDatatable
  # Sortable columns mapping to database columns
  SORTABLE_COLUMNS = {
    0 => 'invoices.invoice_number',
    1 => 'companies.name',
    2 => 'invoices.total',
    3 => 'invoices.issue_date',
    5 => 'invoices.status'
  }.freeze

  # Searchable columns
  SEARCHABLE_COLUMNS = [
    'invoices.invoice_number',
    'companies.name',
    'sale_froms_invoices.name',
    'invoices.status'
  ].freeze

  def initialize(view, current_user, options = {})
    super(view, current_user)
    @invoice_type = options[:invoice_type]
    @archived = options[:archived]
    @quote = options[:quote]
  end

  def records_total
    base_scope.count
  end

  def records_filtered
    filtered_scope.count
  end

  def filtered_records
    filtered_scope
  end

  def total_amount
    filtered_scope.unscope(:order).sum("COALESCE(NULLIF(invoices.total->>'grand_total', ''), '0')::numeric").to_f
  end

  def formatted_total_amount
    sym = current_user.currency.present? ? User.currency_symbol(current_user.currency) : "₱"
    formatted = number_with_precision(total_amount, precision: 2, delimiter: ',')
    "#{sym} #{formatted}"
  end

  def data
    records = paginate(filtered_scope).to_a
    preload_associated_credit_notes(records)

    records.map do |invoice|
      {
        'DT_RowId' => "invoice_#{invoice.id}",
        'checkbox' => format_checkbox(invoice),
        'invoice_number' => invoice_link(invoice),
        'counterparty' => counterparty_name(invoice),
        'total' => format_total(invoice),
        'issue_date' => format_date(invoice.issue_date),
        'attachments' => format_attachments(invoice),
        'status' => format_status(invoice),
        'preview' => format_preview(invoice),
        'history' => format_history(invoice),
        'actions' => format_actions(invoice)
      }
    end
  end

  private

  def preload_associated_credit_notes(records)
    standard_invoices = records.select(&:standard?)
    return if standard_invoices.empty?

    standard_ids = standard_invoices.map(&:id).compact
    standard_numbers = standard_invoices.map(&:invoice_number).compact.uniq

    linked_original_ids = if standard_ids.any?
      current_user.invoices
        .where(invoice_category: "credit_note", credit_note_original_invoice_id: standard_ids)
        .pluck(:credit_note_original_invoice_id)
        .to_set
    else
      Set.new
    end

    existing_credit_notes = if standard_numbers.any?
      current_user.invoices
        .where(invoice_category: "credit_note", invoice_number: standard_numbers)
        .pluck(:invoice_number, :invoice_type, :sale_from_id)
        .map { |num, type, sf_id| "#{num}_#{type}_#{sf_id}" }
        .to_set
    else
      Set.new
    end

    standard_invoices.each do |inv|
      key = "#{inv.invoice_number}_#{inv.invoice_type}_#{inv.sale_from_id}"
      has_cn = linked_original_ids.include?(inv.id) || existing_credit_notes.include?(key)
      inv.instance_variable_set(:@has_associated_credit_note, has_cn)
    end
  end

  def sortable_columns
    counterparty_col = if @invoice_type == 'purchase' || is_purchase_table?
      'COALESCE(sale_froms_invoices.name, companies.name)'
    else
      'COALESCE(companies.name, sale_froms_invoices.name)'
    end

    total_col = "COALESCE(NULLIF(invoices.total->>'grand_total', ''), '0')::numeric"

    {
      0 => 'invoices.invoice_number', # Fallback for legacy tests
      1 => 'invoices.invoice_number',
      2 => counterparty_col,
      3 => total_col,
      4 => 'invoices.issue_date',
      5 => 'invoices.status',         # Fallback for legacy tests
      6 => 'invoices.status',
      'invoice_number' => 'invoices.invoice_number',
      'counterparty' => counterparty_col,
      'total' => total_col,
      'issue_date' => 'invoices.issue_date',
      'status' => 'invoices.status'
    }
  end

  def base_scope
    scope = current_user.invoices
      .includes(:recipient_company, :sale_from, :payments)
      .left_joins(:recipient_company, :sale_from)
      .with_attached_attachments
      .where(archived: @archived)

    if @quote
      scope = scope.where(invoice_category: 'quote')
    else
      scope = scope.where.not(invoice_category: 'quote')
    end

    scope = scope.where(invoice_type: @invoice_type) if @invoice_type.present?

    # Default ordering by most recent first
    scope.order(issue_date: :desc, created_at: :desc)
  end

  def filtered_scope
    scope = base_scope

    # Apply column-specific status filter if present
    status_filter = column_search_value('status') || column_search_value('6') || column_search_value('5') || params[:status]
    if status_filter.present?
      clean_status = status_filter.to_s.gsub(/[\^\$]/, '').strip.downcase.tr(' ', '_')
      scope = scope.where(status: clean_status) if clean_status.present?
    end

    # Apply column-specific total filter if present
    total_filter = column_search_value('total') || column_search_value('3')
    if total_filter.present?
      clean_total = total_filter.to_s.gsub(/[\^\$]/, '').gsub(/[^0-9.]/, '')
      if clean_total.present?
        scope = scope.where(
          "CAST(invoices.total->>'grand_total' AS text) ILIKE :ct OR REPLACE(CAST(invoices.total->>'grand_total' AS text), ',', '') ILIKE :ct",
          ct: "%#{clean_total}%"
        )
      end
    end

    # Apply search if provided (searches invoice number, counterparty, status, and total price)
    if search_value.present?
      scope = apply_search(scope, SEARCHABLE_COLUMNS)
    end

    # Apply ordering - default to most recent first
    apply_order(scope, sortable_columns)
  end

  def apply_search(relation, _columns = nil)
    return relation if search_value.blank?

    text_columns = [
      'invoices.invoice_number',
      'companies.name',
      'sale_froms_invoices.name',
      'invoices.status'
    ]

    conditions = text_columns.map { |col| "#{col} ILIKE :term" }
    bind_params = { term: "%#{search_value}%" }

    # Search against total price (both raw text and comma-removed text)
    conditions << "CAST(invoices.total->>'grand_total' AS text) ILIKE :term"
    conditions << "REPLACE(CAST(invoices.total->>'grand_total' AS text), ',', '') ILIKE :term"

    # Also clean currency/commas to match numeric values (e.g. "₱560" -> "560", "1,500" -> "1500")
    clean_numeric = search_value.to_s.gsub(/[^0-9.]/, '')
    if clean_numeric.present? && clean_numeric != search_value
      conditions << "CAST(invoices.total->>'grand_total' AS text) ILIKE :clean_num"
      conditions << "REPLACE(CAST(invoices.total->>'grand_total' AS text), ',', '') ILIKE :clean_num"
      bind_params[:clean_num] = "%#{clean_numeric}%"
    end

    relation.where(conditions.join(' OR '), bind_params)
  end

  def format_checkbox(invoice)
    content_tag(:div, class: 'form-check d-flex justify-content-center mb-0') do
      tag.input(
        type: 'checkbox',
        class: 'form-check-input invoice-row-checkbox',
        value: invoice.id,
        id: "invoice_checkbox_#{invoice.id}",
        data: {
          invoice_id: invoice.id,
          invoice_number: invoice.invoice_number,
          status: invoice.status,
          archived: invoice.archived?,
          invoice_type: invoice.invoice_type,
          allowed_actions: allowed_bulk_actions(invoice).join(',')
        },
        'aria-label': "Select invoice #{invoice.invoice_number}"
      )
    end
  end

  def invoice_link(invoice)
    badges = []

    if invoice.credit_note?
      badges << '<span class="badge badge_cn ms-1">CN</span>'
    elsif invoice.has_associated_credit_note?
      badges << '<span class="badge badge_has_cn ms-1">Has CN</span>'
    end

    link_params = { tab: active_tab }
    link_params[:subtab] = 'archived' if @archived

    link = link_to(
      invoice.invoice_number,
      url_helpers.invoice_path(invoice, link_params),
      class: 'preview-invoice preview-invoice-mobile fw-semibold text-primary text-decoration-none',
      data: { id: invoice.id }
    )
    (link + badges.join).html_safe
  end

  def counterparty_name(invoice)
    name = if @invoice_type == 'purchase' || is_purchase_table?
      invoice.sale_from&.name || '—'
    else
      invoice.recipient_company&.name || '—'
    end

    content_tag(:div, truncate(name, length: 30), class: 'text-truncate fw-medium', title: name)
  end

  def format_total(invoice)
    symbol = invoice.currency_symbol
    amount = number_with_precision(invoice.total.to_h['grand_total'].to_f, precision: 2, delimiter: ',')
    "#{symbol} #{amount}"
  end

  def format_date(date)
    date&.strftime('%b %d, %Y') || '—'
  end

  def format_attachments(invoice)
    return content_tag(:span, '—', class: 'text-muted') if invoice.recurring_sub_invoice?
    if invoice.attachments.attached?
      file_count = invoice.attachments.count
      label = file_count > 1 ? "#{file_count} Files" : 'Files'
      button = content_tag(:button,
        "<i class=\"fa-solid fa-paperclip me-1\"></i>#{label}".html_safe,
        class: 'btn btn-xs btn-outline-primary rounded-pill px-2.5 py-1 extra-small fw-medium text-nowrap',
        data: {
          'bs-toggle' => 'modal',
          'bs-target' => "#attachmentModal-#{invoice.id}"
        },
        title: 'View Attachments'
      )

      # Build modal HTML for attachments
      modal_items = invoice.attachments.map do |file|
        render_attachment_item(file)
      end.join

      modal = content_tag(:div, class: 'modal fade attachment-modal', id: "attachmentModal-#{invoice.id}", tabindex: '-1', 'aria-labelledby': "attachmentModalLabel-#{invoice.id}", 'aria-hidden': 'true') do
        content_tag(:div, class: 'modal-dialog modal-dialog-centered modal-md') do
          content_tag(:div, class: 'modal-content shadow-lg border-0 rounded-4 overflow-hidden') do
            header = content_tag(:div, class: 'modal-header border-0 pb-3 pt-4 px-4 d-flex align-items-center justify-content-between') do
              title_wrap = content_tag(:div) do
                title_el = content_tag(:h5, 'Attachments', class: 'modal-title fw-bold text-main fs-5 mb-0', id: "attachmentModalLabel-#{invoice.id}")
                subtitle_el = content_tag(:div, "#{file_count} #{file_count == 1 ? 'file' : 'files'} attached to this invoice", class: 'text-muted extra-small mt-0.5')
                title_el + subtitle_el
              end
              close_btn = content_tag(:button, '', type: 'button', class: 'btn-close', data: { 'bs-dismiss': 'modal' }, 'aria-label': 'Close')
              title_wrap + close_btn
            end
            body = content_tag(:div, class: 'modal-body p-4 pt-1') do
              content_tag(:div, modal_items.html_safe, class: 'attachment-list d-flex flex-column gap-3', style: 'max-height: 65vh; overflow-y: auto;')
            end
            header + body
          end
        end
      end

      button + modal
    else
      content_tag(:span, '—', class: 'text-muted')
    end
  end

  def render_attachment_item(file)
    file_url = view.url_for(file)
    filename = file.filename.to_s
    content_type = file.content_type.to_s
    bytes = file.blob&.byte_size || (file.byte_size rescue nil)
    formatted_size = (bytes && bytes > 0) ? view.number_to_human_size(bytes) : nil
    uploaded_date = (file.created_at || file.blob&.created_at)&.strftime('%b %d, %Y')
    view_url = view.rails_blob_path(file, disposition: 'inline')
    download_url = view.rails_blob_path(file, disposition: 'attachment')

    if content_type.start_with?("image/")
      content_tag(:div, class: 'attachment-card p-3 rounded-3 border mb-1') do
        content_tag(:div, class: 'd-flex flex-column align-items-center justify-content-center bg-light border rounded-3 p-2 mb-3', style: 'min-height: 200px;') do
          img_link = link_to(file_url, target: "_blank", class: 'd-block text-center w-100 mb-2') do
            tag.img(src: file_url, class: 'img-fluid rounded shadow-sm', style: 'max-height: 70vh; object-fit: contain;', alt: 'Attachment', loading: 'lazy')
          end
          img_link
        end +
        content_tag(:div, class: 'w-100 d-flex flex-column flex-sm-row align-items-sm-center justify-content-between gap-2.5 pt-1') do
          name_and_meta = content_tag(:div, class: 'min-w-0 flex-grow-1 text-start me-2', style: 'min-width: 0;') do
            name_span = content_tag(:div, filename, class: 'attachment-filename fw-semibold text-truncate text-main', style: 'min-width: 0;', title: filename)
            type_label = (content_type.split('/').last.upcase.presence || 'IMAGE')
            meta_div = content_tag(:div, class: 'attachment-meta small text-muted d-flex align-items-center gap-1.5 flex-wrap mt-0.5') do
              badge_span = content_tag(:span, type_label, class: 'badge attachment-type-badge attachment-type-image')
              items = [badge_span]
              if formatted_size.present?
                items << content_tag(:span, '•', class: 'text-muted opacity-50')
                items << content_tag(:span, formatted_size, class: 'attachment-size-text')
              end
              if uploaded_date.present?
                items << content_tag(:span, '•', class: 'text-muted opacity-50')
                items << content_tag(:span, uploaded_date, class: 'attachment-date-text')
              end
              items.join.html_safe
            end
            name_span + meta_div
          end
          action_buttons = content_tag(:div, class: 'attachment-actions d-flex align-items-center gap-2 flex-shrink-0 ms-auto ms-sm-0') do
            view_link = link_to(
              "<i class=\"fa-solid fa-eye me-1.5\"></i><span>View</span>".html_safe,
              file_url,
              target: '_blank',
              class: 'btn btn-sm btn-primary attachment-action-view d-inline-flex align-items-center px-3 py-1.5 rounded-3 fw-medium text-nowrap',
              title: "View #{filename}"
            )
            download_link = link_to(
              "<i class=\"fa-solid fa-download me-1.5\"></i><span>Download</span>".html_safe,
              download_url,
              target: '_blank',
              download: filename,
              class: 'btn btn-sm btn-outline-secondary attachment-action-download d-inline-flex align-items-center px-3 py-1.5 rounded-3 fw-medium text-nowrap',
              title: "Download #{filename}"
            )
            view_link + download_link
          end
          name_and_meta + action_buttons
        end
      end
    else
      is_pdf = content_type == 'application/pdf' || filename.downcase.end_with?('.pdf')
      file_type = is_pdf ? 'PDF' : (filename.split('.').last.upcase.presence || 'FILE')
      icon_class = is_pdf ? 'fa-file-pdf' : 'fa-file-lines'
      icon_box_class = is_pdf ? 'attachment-icon-pdf' : 'attachment-icon-generic'
      type_badge_class = is_pdf ? 'attachment-type-pdf' : 'attachment-type-generic'

      content_tag(:div, class: 'attachment-card p-3 rounded-3 border d-flex flex-column flex-sm-row align-items-sm-center justify-content-between gap-3') do
        left_box = content_tag(:div, class: 'd-flex align-items-center gap-3 min-w-0 flex-grow-1', style: 'min-width: 0;') do
          icon_div = content_tag(:div, class: "attachment-icon-box #{icon_box_class} rounded-3 d-flex align-items-center justify-content-center flex-shrink-0") do
            content_tag(:i, '', class: "fa-solid #{icon_class} fs-4")
          end

          info_div = content_tag(:div, class: 'min-w-0 flex-grow-1 text-start', style: 'min-width: 0;') do
            name_div = content_tag(:div, filename, class: 'attachment-filename fw-semibold text-truncate text-main', title: filename)

            meta_div = content_tag(:div, class: 'attachment-meta small text-muted d-flex align-items-center gap-1.5 flex-wrap mt-1') do
              badge_span = content_tag(:span, file_type, class: "badge attachment-type-badge #{type_badge_class}")
              items = [badge_span]
              if formatted_size.present?
                items << content_tag(:span, '•', class: 'text-muted opacity-50')
                items << content_tag(:span, formatted_size, class: 'attachment-size-text')
              end
              if uploaded_date.present?
                items << content_tag(:span, '•', class: 'text-muted opacity-50')
                items << content_tag(:span, uploaded_date, class: 'attachment-date-text')
              end
              items.join.html_safe
            end
            name_div + meta_div
          end

          icon_div + info_div
        end

        actions_div = content_tag(:div, class: 'attachment-actions d-flex align-items-center gap-2 flex-shrink-0 ms-auto ms-sm-0') do
          view_btn = link_to(
            "<i class=\"fa-solid fa-eye me-1.5\"></i><span>View</span>".html_safe,
            view_url,
            target: '_blank',
            class: 'btn btn-sm btn-primary attachment-action-view d-inline-flex align-items-center px-3 py-1.5 rounded-3 fw-medium text-nowrap',
            title: "View #{filename}"
          )

          download_btn = link_to(
            "<i class=\"fa-solid fa-download me-1.5\"></i><span>Download</span>".html_safe,
            download_url,
            target: '_blank',
            download: filename,
            class: 'btn btn-sm btn-outline-secondary attachment-action-download d-inline-flex align-items-center px-3 py-1.5 rounded-3 fw-medium text-nowrap',
            title: "Download #{filename}"
          )

          view_btn + download_btn
        end

        left_box + actions_div
      end
    end
  end

  def format_status(invoice)
    if invoice.quote? && invoice.invoice_type == 'purchase' && invoice.status == 'sent'
      'Received'
    elsif invoice.status == 'partially_paid'
      'Partially Paid'
    else
      invoice.status.to_s.capitalize
    end
  end

  def format_preview(invoice)
    doc_label = invoice.standard? ? "Invoice" : invoice.invoice_category.humanize
    content_tag(:div, class: 'd-flex justify-content-center align-items-center') do
      content_tag(
        :button,
        type: 'button',
        class: 'btn btn-sm btn-outline-danger rounded-circle d-inline-flex align-items-center justify-content-center btn-preview-pdf-icon preview-invoice',
        title: "Preview #{doc_label} PDF",
        aria: { label: "Preview #{doc_label} #{invoice.invoice_number} PDF" },
        data: {
          id: invoice.id,
          bs_toggle: 'tooltip'
        },
        style: 'width: 32px; height: 32px; padding: 0;'
      ) do
        content_tag(:i, '', class: 'fa-solid fa-file-pdf fs-7')
      end
    end
  end

  def format_history(invoice)
    title = invoice.standard? ? "Invoice ##{invoice.invoice_number}" : "#{invoice.invoice_category.humanize} ##{invoice.invoice_number}"
    content_tag(:div, class: 'd-flex justify-content-center align-items-center') do
      content_tag(
        :button,
        type: 'button',
        class: 'btn btn-sm btn-outline-secondary rounded-circle d-inline-flex align-items-center justify-content-center btn-history-icon open-activity-timeline-btn',
        title: 'View History',
        data: {
          trackable_type: 'Invoice',
          trackable_id: invoice.id,
          resource_title: title,
          resource_number: invoice.invoice_number,
          bs_toggle: 'tooltip'
        },
        style: 'width: 32px; height: 32px; padding: 0;'
      ) do
        content_tag(:i, '', class: 'fa-solid fa-clock-rotate-left fs-7')
      end
    end
  end

  def format_actions(invoice)
    dropdown = content_tag(:div, class: 'dropdown text-center') do
      button = content_tag(:button,
        '<i class="fa-solid fa-ellipsis-vertical"></i>'.html_safe,
        class: 'btn btn-sm btn-action-dropdown text-muted',
        type: 'button',
        id: "actionsDropdown_#{invoice.id}",
        data: { 'bs-toggle' => 'dropdown' },
        'aria-expanded' => 'false',
        title: 'Actions'
      )

      menu_items = build_action_items(invoice)
      menu = content_tag(:ul, menu_items.html_safe, class: 'dropdown-menu dropdown-menu-end shadow-sm border-0 py-1', 'aria-labelledby' => "actionsDropdown_#{invoice.id}")

      button + menu
    end

    modal = if is_purchase_table? && invoice.status == 'approved' && !invoice.has_associated_credit_note? && !invoice.quote?
      view.render(partial: 'invoices/partials/submit_tax_documents_modal', formats: [:html], locals: { invoice: invoice })
    else
      ''
    end

    payment_modal = if invoice.invoice_type == 'sale' && %w[sent approved partially_paid].include?(invoice.status) && !is_purchase_table? && !is_received_quotes_table? && !invoice.has_associated_credit_note?
      view.render(partial: 'invoices/partials/record_payment_modal', formats: [:html], locals: { invoice: invoice })
    else
      ''
    end

    dropdown + modal + payment_modal
  end

  def build_action_items(invoice)
    items = []

    # Preview
    items << content_tag(:li) do
      link_to('Preview', '#', class: 'dropdown-item preview-invoice', data: { id: invoice.id })
    end

    items << content_tag(:li, '', class: 'dropdown-divider')

    # Download PDF
    items << content_tag(:li) do
      link_to('Download PDF', '#', class: 'dropdown-item download-pdf', data: { id: invoice.id })
    end

    # Edit (draft only)
    if invoice.status == 'draft'
      edit_params = { tab: active_tab }
      edit_params[:subtab] = 'archived' if @archived
      items << content_tag(:li) do
        link_to('Edit', url_helpers.edit_invoice_path(invoice, edit_params), class: 'dropdown-item')
      end
      items << content_tag(:li, '', class: 'dropdown-divider')
    end

    # Use as Draft
    if invoice.status != 'draft' && !is_purchase_table?
      items << content_tag(:li) do
        link_to('Use as Draft',
          url_helpers.new_invoice_path(template_id: invoice.id, tab: active_tab),
          class: 'dropdown-item')
      end
    end

    # Mark as Partially Paid
    if invoice.invoice_type == 'sale' && %w[sent approved partially_paid].include?(invoice.status) && !is_purchase_table? && !is_received_quotes_table? && !invoice.has_associated_credit_note?
      items << content_tag(:li) do
        link_to('Mark as Partially Paid', '#',
          class: 'dropdown-item',
          data: {
            'bs-toggle' => 'modal',
            'bs-target' => "#recordPaymentModal-#{invoice.id}"
          })
      end
    end

    # Mark as Paid (only seller/issuer of sale invoice can mark as paid)
    if can_mark_paid?(invoice)
      items << content_tag(:li) do
        link_to('Mark as Paid',
          url_helpers.mark_as_paid_invoice_path(invoice, tab: active_tab),
          data: { turbo_method: :patch, turbo_confirm: 'Mark this invoice as paid?' },
          class: 'dropdown-item')
      end
    end

    # Create Credit Note
    if invoice.standard? && invoice.invoice_type == 'sale' && %w[sent approved partially_paid paid].include?(invoice.status)
      items << content_tag(:li) do
        link_to('Create Credit Note',
          url_helpers.new_invoice_path(original_invoice_id: invoice.id, category: 'credit_note', tab: active_tab),
          class: 'dropdown-item')
      end
    end

    # Approve / Reject (purchase pending)
    if can_approve_or_reject?(invoice)
      items << content_tag(:li) do
        link_to('Approve',
          url_helpers.approve_invoice_path(invoice, tab: active_tab),
          data: { turbo_method: :patch, turbo_confirm: 'Approve this purchase invoice?' },
          class: 'dropdown-item')
      end
      items << content_tag(:li) do
        link_to('Reject',
          url_helpers.reject_invoice_path(invoice, tab: active_tab),
          data: { turbo_method: :patch, turbo_confirm: 'Reject this purchase invoice?' },
          class: 'dropdown-item')
      end
    end

    # Submit Tax Documents (purchase approved, not quote)
    if is_purchase_table? && invoice.status == 'approved' && !invoice.has_associated_credit_note? && !invoice.quote?
      items << content_tag(:li) do
        link_to('Submit Tax Documents', '#',
          class: 'dropdown-item',
          data: { 'bs-toggle' => 'modal', 'bs-target' => "#submitTaxModal-#{invoice.id}" })
      end
    end

    items << content_tag(:li, '', class: 'dropdown-divider') if items.size > 5

    # Archive/Unarchive
    if can_toggle_archive?(invoice)
      action = invoice.archived? ? 'Unarchive' : 'Archive'
      path = invoice.archived? ?
        url_helpers.unarchive_invoice_path(invoice, tab: active_tab) :
        url_helpers.archive_invoice_path(invoice, tab: active_tab)

      items << content_tag(:li) do
        link_to(action, path,
          data: { turbo_method: :patch, turbo_confirm: "#{action} this invoice?" },
          class: invoice.archived? ? 'dropdown-item' : 'dropdown-item')
      end
    end

    # Delete (draft only)
    if can_delete?(invoice)
      items << content_tag(:li) do
        link_to('Delete',
          url_helpers.invoice_path(invoice, tab: active_tab),
          data: { turbo_method: :delete, turbo_confirm: 'Are you sure you want to delete this invoice?' },
          class: 'dropdown-item text-danger')
      end
    end

    items.join.html_safe
  end

  # Bulk action keys (matching InvoicesController#bulk_action) permitted for this row.
  # Mirrors the per-row Actions dropdown so bulk options never exceed row options.
  def allowed_bulk_actions(invoice)
    actions = []
    actions << 'mark_paid' if can_mark_paid?(invoice)
    actions.push('mark_approved', 'mark_rejected') if can_approve_or_reject?(invoice)
    actions << (invoice.archived? ? 'unarchive' : 'archive') if can_toggle_archive?(invoice)
    actions << 'destroy' if can_delete?(invoice)
    actions
  end

  def can_mark_paid?(invoice)
    invoice.invoice_type == 'sale' &&
      %w[approved sent partially_paid].include?(invoice.status) &&
      !is_purchase_table? && !is_received_quotes_table? &&
      !invoice.has_associated_credit_note?
  end

  def can_approve_or_reject?(invoice)
    invoice.invoice_type == 'purchase' && invoice.status == 'pending' && !invoice.has_associated_credit_note?
  end

  def can_toggle_archive?(invoice)
    !invoice.has_associated_credit_note?
  end

  def can_delete?(invoice)
    invoice.status == 'draft'
  end

  def active_tab
    params[:tab] || 'sales-invoices'
  end

  def is_purchase_table?
    active_tab&.include?('purchase')
  end

  def is_received_quotes_table?
    active_tab&.include?('received-quotes')
  end
end
