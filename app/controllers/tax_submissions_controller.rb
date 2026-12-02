class TaxSubmissionsController < ApplicationController
  before_action :authenticate_user!
  before_action :set_tax_submission, only: [ :show, :update, :destroy ]
  before_action -> { store_back_url(:tax_submissions_incoming_back_url) }, only: [:index]

  def index
    Rails.logger.info "DEBUG: TaxSubmissionsController#index executing"
    load_incoming_submissions
  end

  def home
    Rails.logger.info "DEBUG: TaxSubmissionsController#home executing"
    load_home_submissions
    @companies = companies_with_approved_invoices
    
    # Pre-fill company (and optionally invoice for resubmission) if provided
    if params[:company_id].present?
      @tax_submission = TaxSubmission.new(invoice_id: params[:invoice_id], company_id: params[:company_id])
    else
      @tax_submission = TaxSubmission.new # For the modal form
    end
  end

  def show
    respond_to do |format|
      format.js
      format.html
    end
  end

  def create
    TaxSubmission.transaction do
      # Validate invoice selection
      if tax_submission_params[:invoice_id].blank?
        @tax_submission = TaxSubmission.new(tax_submission_params)
        @tax_submission.errors.add(:invoice_id, "must be selected")
        @companies = companies_with_approved_invoices
        load_home_submissions

        respond_to do |format|
          format.html { render :home }
          format.turbo_stream { redirect_back fallback_location: tax_submissions_home_path, alert: "Please select an invoice number." }
        end
        return
      end

      invoice = Invoice.find_by(id: tax_submission_params[:invoice_id])

      unless invoice
        redirect_back fallback_location: tax_submissions_home_path, alert: "The selected invoice could not be found. Please try again."
        raise ActiveRecord::Rollback
      end

      # Identify the target company (Vendor for Purchase, Customer for Sale)
      my_company_ids = (current_user.companies.pluck(:id) << current_user.company_id).compact.uniq

      if invoice.invoice_type == "purchase"
        target_company = invoice.sale_from || (invoice.user.company if invoice.user && !my_company_ids.include?(invoice.user.company_id)) || invoice.recipient_company
      else
        target_company = invoice.recipient_company
      end

      # Merge the correct company_id and sender email into params
      submission_params = tax_submission_params.merge(
        company_id: target_company&.id,
        email: tax_submission_params[:email].presence || current_user.email
      )

      @tax_submission = TaxSubmission.new(submission_params)

      if @tax_submission.save
        ActivityLogger.log_tax_submitted(@tax_submission, current_user)
        begin
          TaxSubmissionMailer.confirmation_email(@tax_submission).deliver_later
          TaxSubmissionMailer.notify_invoice_sender(@tax_submission)&.deliver_later
          NotificationService.notify_tax_submitted(@tax_submission, current_user)
        rescue StandardError => e
          Rails.logger.error "Notification/Mailer Error in TaxSubmissionsController#create: #{e.message}"
        end
        redirect_to determine_redirect_target, status: :see_other, notice: "Tax documents submitted successfully."
      else
        error_message = @tax_submission.errors.full_messages.join(", ")
        @companies = companies_with_approved_invoices
        load_home_submissions

        respond_to do |format|
          format.html { render :home }
          format.turbo_stream { redirect_back fallback_location: tax_submissions_home_path, status: :see_other, alert: "Failed to submit tax documents: #{error_message}" }
        end
        raise ActiveRecord::Rollback
      end
    end
  end

  def update
    previous_state = {
      "reviewed" => @tax_submission.reviewed?,
      "processed" => @tax_submission.processed?,
      "archived" => @tax_submission.archived?
    }

    if @tax_submission.update(tax_submission_params)
      changed_previous = {}
      if @tax_submission.saved_change_to_reviewed?
        changed_previous["reviewed"] = previous_state["reviewed"]
        ActivityLogger.log_tax_status_updated(@tax_submission, current_user, "reviewed", @tax_submission.reviewed?)
      end
      if @tax_submission.saved_change_to_processed?
        changed_previous["processed"] = previous_state["processed"]
        ActivityLogger.log_tax_status_updated(@tax_submission, current_user, "processed", @tax_submission.processed?)
      end
      if @tax_submission.saved_change_to_archived?
        changed_previous["archived"] = previous_state["archived"]
        ActivityLogger.log_tax_status_updated(@tax_submission, current_user, "archived", @tax_submission.archived?)
      end
      notice = "Submission updated."
      NotificationService.notify_tax_status_updated(@tax_submission, notice, current_user)

      undo_return_to = if params[:redirect_to].present?
                         sanitize_safe_redirect(params[:redirect_to], tax_submissions_path)
                       else
                         safe_return_path(tax_submissions_home_path)
                       end

      if changed_previous.any?
        @undo_notice = notice
        @undo_token = set_undo_flash(
          action: "tax_submission_update",
          data: { id: @tax_submission.id, previous: changed_previous },
          return_to: undo_return_to,
          now: request.format.js?
        )
      end

      respond_to do |format|
        format.js
        format.html do
          if params[:redirect_to].present?
            redirect_to sanitize_safe_redirect(params[:redirect_to], tax_submissions_path), status: :see_other, notice: notice
          else
            redirect_back fallback_location: root_path, status: :see_other, notice: notice
          end
        end
      end
    else
      alert = "Failed to update."
      respond_to do |format|
        format.js { render js: "alert(#{alert.to_json});" }
        format.html do
          if params[:redirect_to].present?
            redirect_to sanitize_safe_redirect(params[:redirect_to], tax_submissions_path), status: :see_other, alert: alert
          else
            redirect_back fallback_location: root_path, status: :see_other, alert: alert
          end
        end
      end
    end
  end

  def destroy
    if @tax_submission.destroy
      redirect_back fallback_location: root_path, status: :see_other, notice: "Submission deleted successfully."
    else
      redirect_back fallback_location: root_path, status: :see_other, alert: "Failed to delete submission."
    end
  end

  def bulk_action
    action_type = params[:bulk_action]
    submission_ids = Array(params[:tax_submission_ids]).map(&:to_i).reject(&:zero?)

    if submission_ids.empty?
      redirect_back fallback_location: tax_submissions_home_path, status: :see_other, alert: "No submissions selected."
      return
    end

    submissions = accessible_submissions_scope.where(id: submission_ids)

    if submissions.empty?
      redirect_back fallback_location: tax_submissions_home_path, status: :see_other, alert: "No authorized submissions found to perform this action."
      return
    end

    case action_type
    when "archive"
      count = 0
      changed_ids = []
      submissions.each do |sub|
        was_archived = sub.archived?
        if sub.update(archived: true)
          count += 1
          changed_ids << sub.id unless was_archived
          ActivityLogger.log_tax_status_updated(sub, current_user, "archived", true)
        end
      end
      if changed_ids.any? && changed_ids.size <= UndoActionService::MAX_BULK_IDS
        set_undo_flash(
          action: "tax_submissions_bulk_archive",
          data: { ids: changed_ids },
          return_to: safe_return_path(tax_submissions_home_path)
        )
      end
      notice = "Successfully archived #{count} #{'submission'.pluralize(count)}."
      redirect_back fallback_location: tax_submissions_home_path, status: :see_other, notice: notice
    when "unarchive"
      count = 0
      changed_ids = []
      submissions.each do |sub|
        was_archived = sub.archived?
        if sub.update(archived: false)
          count += 1
          changed_ids << sub.id if was_archived
          ActivityLogger.log_tax_status_updated(sub, current_user, "archived", false)
        end
      end
      if changed_ids.any? && changed_ids.size <= UndoActionService::MAX_BULK_IDS
        set_undo_flash(
          action: "tax_submissions_bulk_unarchive",
          data: { ids: changed_ids },
          return_to: safe_return_path(tax_submissions_home_path)
        )
      end
      notice = "Successfully unarchived #{count} #{'submission'.pluralize(count)}."
      redirect_back fallback_location: tax_submissions_home_path, status: :see_other, notice: notice
    when "destroy"
      deleted_count = 0
      skipped_count = 0
      submissions.each do |sub|
        if sub.processed? || sub.reviewed?
          skipped_count += 1
        else
          sub.destroy
          deleted_count += 1
        end
      end

      if deleted_count > 0 && skipped_count > 0
        notice = "Successfully deleted #{deleted_count} #{'submission'.pluralize(deleted_count)}. #{skipped_count} #{'submission'.pluralize(skipped_count)} skipped because already processed or reviewed."
        redirect_back fallback_location: tax_submissions_home_path, status: :see_other, notice: notice
      elsif deleted_count > 0
        notice = "Successfully deleted #{deleted_count} #{'submission'.pluralize(deleted_count)}."
        redirect_back fallback_location: tax_submissions_home_path, status: :see_other, notice: notice
      else
        alert = "Cannot delete the selected #{'submission'.pluralize(skipped_count)} because already processed or reviewed."
        redirect_back fallback_location: tax_submissions_home_path, status: :see_other, alert: alert
      end
    else
      redirect_back fallback_location: tax_submissions_home_path, status: :see_other, alert: "Invalid action."
    end
  end

  def fetch_invoices
    company_id = params[:company_id]

    if company_id.blank?
      render json: [], status: :ok
      return
    end

    my_company_ids = current_user.companies.pluck(:id) << current_user.company_id
    my_company_ids = my_company_ids.compact.uniq

    # Find invoices related to the user or their company (include approved and paid invoices)
    invoices = Invoice.where("user_id = ? OR recipient_company_id IN (?) OR sale_from_id IN (?)", current_user.id, my_company_ids, my_company_ids)
                           .where(status: [ "approved", "paid" ])
                           .where(archived: [ false, nil ])
                           .where.not(invoice_category: "quote")
                           .where("(invoice_type = 'sale' AND recipient_company_id = :company_id) OR (invoice_type = 'purchase' AND sale_from_id = :company_id)", company_id: company_id)
                           .order(created_at: :desc, id: :desc)

    render json: invoices.map { |inv|
      {
        id: inv.id,
        invoice_number: inv.invoice_number,
        display_name: inv.invoice_number
      }
    }
  end

  private

  def load_incoming_submissions
    @active_tab = params[:tab].to_s.downcase == "archived" ? "archived" : "active"
    my_company_ids = (current_user.companies.pluck(:id) << current_user.company_id).compact.uniq
    scope = submission_scope

    @unarchived_submissions = scope.where(company_id: my_company_ids)
                                   .where(archived: [ false, nil ])
                                   .order(created_at: :desc)

    @archived_submissions = scope.where(company_id: my_company_ids)
                                 .where(archived: true)
                                 .order(created_at: :desc)
  end

  def load_home_submissions
    load_sent_submissions

    my_company_ids = (current_user.companies.pluck(:id) << current_user.company_id).compact.uniq
    @has_incoming_submissions_access = my_company_ids.any?

    if @has_incoming_submissions_access
      scope = submission_scope
      @incoming_unarchived_submissions = scope.where(company_id: my_company_ids)
                                              .where(archived: [ false, nil ])
                                              .order(created_at: :desc)

      @incoming_archived_submissions = scope.where(company_id: my_company_ids)
                                            .where(archived: true)
                                            .order(created_at: :desc)
    else
      @incoming_unarchived_submissions = TaxSubmission.none
      @incoming_archived_submissions = TaxSubmission.none
    end

    raw_tab = params[:tab].to_s.downcase
    raw_subtab = params[:subtab].to_s.downcase

    if raw_tab == "incoming" && @has_incoming_submissions_access
      @active_section = "incoming"
      @active_subtab = raw_subtab == "archived" ? "archived" : "active"
    elsif raw_tab == "archived"
      @active_section = "outgoing"
      @active_subtab = "archived"
    else
      @active_section = "outgoing"
      @active_subtab = raw_subtab == "archived" ? "archived" : "active"
    end

    @active_tab = @active_subtab
  end

  def load_sent_submissions
    @active_tab = params[:tab].to_s.downcase == "archived" ? "archived" : "active"
    my_company_ids = (current_user.companies.pluck(:id) << current_user.company_id).compact.uniq
    scope = submission_scope

    # Invoices where I am the creator or my company is the recipient (i.e., I'm the buyer)
    related_invoice_ids = Invoice.where("user_id = ? OR recipient_company_id IN (?) OR sale_from_id IN (?)", current_user.id, my_company_ids, my_company_ids).pluck(:id)

    @unarchived_submissions = scope.where(invoice_id: related_invoice_ids)
                                   .where.not(company_id: my_company_ids) # Focus on what I sent to others
                                   .where(archived: [ false, nil ])
                                   .order(created_at: :desc)

    @archived_submissions = scope.where(invoice_id: related_invoice_ids)
                                 .where.not(company_id: my_company_ids)
                                 .where(archived: true)
                                 .order(created_at: :desc)
  end

  def submission_scope
    TaxSubmission.includes(:company, invoice: [ :recipient_company, :user, :sale_from ])
                 .with_attached_form_2307
                 .with_attached_deposit_slip
  end

  def accessible_submissions_scope
    my_company_ids = (current_user.companies.pluck(:id) << current_user.company_id).compact.uniq
    related_invoice_ids = Invoice.where(
      "user_id = ? OR recipient_company_id IN (?) OR sale_from_id IN (?)",
      current_user.id,
      my_company_ids,
      my_company_ids
    ).pluck(:id)

    TaxSubmission.where("company_id IN (?) OR invoice_id IN (?)", my_company_ids, related_invoice_ids)
  end

  def set_tax_submission
    @tax_submission = accessible_submissions_scope.find_by(id: params[:id])

    unless @tax_submission
      respond_to do |format|
        format.html { redirect_to root_path, alert: "Submission not found." }
        format.js   { render js: "alert('Submission not found.');" }
      end
    end
  end

  def companies_with_approved_invoices
    my_company_ids = current_user.companies.pluck(:id) << current_user.company_id
    my_company_ids = my_company_ids.compact.uniq

    # Find all approved or paid invoices where the user or their company is either the sender or receiver
    invoice_data = Invoice.where("user_id = ? OR recipient_company_id IN (?) OR sale_from_id IN (?)", current_user.id, my_company_ids, my_company_ids)
                                .where(status: [ "approved", "paid" ])
                                .where(invoice_category: [ "standard", "credit_note" ])
                                .where("archived IS NULL OR archived = ?", false)
                                .pluck(:invoice_type, :recipient_company_id, :sale_from_id)

    target_company_ids = invoice_data.map do |type, recipient_id, sale_from_id|
      # If the user's company is involved, identify the *other* party
      if my_company_ids.include?(recipient_id) && my_company_ids.include?(sale_from_id)
        # Both sides are ours? (Internal transaction). This is rare.
        # Just pick the other party from the POV of the invoice owner or type.
        type == "sale" ? recipient_id : sale_from_id
      elsif my_company_ids.include?(recipient_id)
        # We are the buyer/recipient, target is the sender
        sale_from_id
      elsif my_company_ids.include?(sale_from_id)
        # We are the sender/sale_from, target is the recipient
        recipient_id
      else
        # Fallback to previous logic if not explicitly in our company list
        type == "sale" ? recipient_id : sale_from_id
      end
    end.compact.uniq

    # Return the identified companies directly, avoiding restrictive connected_companies filter
    Company.where(id: target_company_ids)
  end

  def tax_submission_params
    params.require(:tax_submission).permit(:reviewed, :processed, :archived, :company_id, :invoice_id, :details, :email, :form_2307, deposit_slip: [])
  end

  def determine_redirect_target
    raw_target = params[:redirect_url].presence || request.referer.presence || tax_submissions_home_path
    sanitize_redirect_url(raw_target)
  end

  def sanitize_redirect_url(url_string)
    return tax_submissions_home_path if url_string.blank?

    begin
      uri = URI.parse(url_string.to_s.strip)

      # Prevent open redirect: if host is present, ensure it matches current request host
      if uri.host.present? && uri.host != request.host
        return tax_submissions_home_path
      end

      # Reject protocol-relative URLs (e.g. "//attacker.com")
      if url_string.to_s.strip.start_with?("//")
        return tax_submissions_home_path
      end

      path = uri.path.presence || tax_submissions_home_path
      query = uri.query

      if query.present?
        params_hash = Rack::Utils.parse_nested_query(query)
        # Strip modal opening or prefill query parameters so modal does not reopen
        params_hash.delete("open_modal")
        params_hash.delete("open_submit_modal")
        params_hash.delete("invoice_id")
        params_hash.delete("company_id")

        if path.include?("/invoices") && !params_hash.key?("tab") && @tax_submission&.invoice.present?
          params_hash["tab"] = (@tax_submission.invoice.invoice_type == "purchase" ? "purchase-invoices" : "sales-invoices")
        end

        new_query = params_hash.to_query
        new_query.present? ? "#{path}?#{new_query}" : path
      else
        if path.include?("/invoices") && @tax_submission&.invoice.present?
          tab = (@tax_submission.invoice.invoice_type == "purchase" ? "purchase-invoices" : "sales-invoices")
          "#{path}?tab=#{tab}"
        else
          path
        end
      end
    rescue URI::InvalidURIError
      tax_submissions_home_path
    end
  end

  def sanitize_safe_redirect(url_string, fallback = tax_submissions_path)
    return fallback if url_string.blank?

    begin
      uri = URI.parse(url_string.to_s.strip)
      return fallback if uri.host.present? && uri.host != request.host
      return fallback if url_string.to_s.strip.start_with?("//")

      path = uri.path.presence || fallback
      query = uri.query.present? ? "?#{uri.query}" : ""
      "#{path}#{query}"
    rescue URI::InvalidURIError
      fallback
    end
  end
end
