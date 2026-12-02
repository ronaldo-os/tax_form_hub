class Admin::TaxSubmissionsController < ApplicationController
  before_action :authenticate_user!
  before_action :authorize_superadmin!
  before_action :set_tax_submission, only: [:show, :update]


  def index
    @active_tab = params[:tab].to_s.downcase == "archived" ? "archived" : "active"
    scope = TaxSubmission.includes(:company, :invoice)
                         .with_attached_form_2307
                         .with_attached_deposit_slip

    @unarchived_submissions = scope.where(archived: [false, nil]).order(created_at: :desc)
    @archived_submissions = scope.where(archived: true).order(created_at: :desc)

    if params[:q].present?
      @unarchived_submissions = @unarchived_submissions.where("email ILIKE ?", "%#{ActiveRecord::Base.sanitize_sql_like(params[:q])}%")
      @archived_submissions = @archived_submissions.where("email ILIKE ?", "%#{ActiveRecord::Base.sanitize_sql_like(params[:q])}%")
    end
  end

  def show
    @tax_submission = TaxSubmission.find(params[:id])

    respond_to do |format|
      format.js
      format.html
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

      message =
        if tax_submission_params.key?(:reviewed) && tax_submission_params.key?(:processed)
          if @tax_submission.reviewed? && @tax_submission.processed?
            "Submission marked as reviewed and processed."
          elsif @tax_submission.reviewed?
            "Submission marked as reviewed. Processed status unchanged."
          elsif @tax_submission.processed?
            "Submission marked as processed. Reviewed status unchanged."
          else
            "Submission unmarked as reviewed and processed."
          end
        elsif tax_submission_params.key?(:reviewed)
          @tax_submission.reviewed? ? "Submission marked as reviewed." : "Submission unmarked as reviewed."
        elsif tax_submission_params.key?(:processed)
          @tax_submission.processed? ? "Submission marked as processed." : "Submission unmarked as processed."
        elsif tax_submission_params.key?(:archived)
          @tax_submission.archived? ? "Submission archived." : "Submission unarchived."
        else
          "Submission updated."
        end

      TaxSubmissionMailer.status_updated(@tax_submission, message).deliver_later
      NotificationService.notify_tax_status_updated(@tax_submission, message, current_user)

      undo_return_to = if params[:redirect_to].present?
                         sanitize_safe_redirect(params[:redirect_to], admin_tax_submissions_path)
                       else
                         safe_return_path(admin_tax_submissions_path)
                       end

      if changed_previous.any?
        @undo_notice = message
        @undo_token = set_undo_flash(
          action: "admin_tax_submission_update",
          data: { id: @tax_submission.id, previous: changed_previous },
          return_to: undo_return_to,
          now: request.format.js?
        )
      end

      respond_to do |format|
        format.js
        format.html do
          if params[:redirect_to].present?
            redirect_to sanitize_safe_redirect(params[:redirect_to], admin_tax_submissions_path), status: :see_other, notice: message
          else
            redirect_back fallback_location: admin_tax_submissions_path, status: :see_other, notice: message
          end
        end
      end
    else
      respond_to do |format|
        format.js { render js: "alert('Failed to update.');" }
        format.html do
          if params[:redirect_to].present?
            redirect_to sanitize_safe_redirect(params[:redirect_to], admin_tax_submissions_path), status: :see_other, alert: "Failed to update."
          else
            redirect_back fallback_location: admin_tax_submissions_path, status: :see_other, alert: "Failed to update."
          end
        end
      end
    end
  end

  def bulk_action
    action_type = params[:bulk_action]
    submission_ids = Array(params[:tax_submission_ids]).map(&:to_i).reject(&:zero?)

    if submission_ids.empty?
      redirect_back fallback_location: admin_tax_submissions_path, status: :see_other, alert: "No submissions selected."
      return
    end

    submissions = TaxSubmission.where(id: submission_ids)
    case action_type
    when "archive"
      count = 0
      changed_ids = []
      submissions.each do |s|
        was_archived = s.archived?
        if s.update(archived: true)
          count += 1
          changed_ids << s.id unless was_archived
        end
      end
      if changed_ids.any? && changed_ids.size <= UndoActionService::MAX_BULK_IDS
        set_undo_flash(
          action: "admin_tax_submissions_bulk_archive",
          data: { ids: changed_ids },
          return_to: safe_return_path(admin_tax_submissions_path)
        )
      end
      redirect_back fallback_location: admin_tax_submissions_path, status: :see_other, notice: "Successfully archived #{count} #{'submission'.pluralize(count)}."
    when "unarchive"
      count = 0
      changed_ids = []
      submissions.each do |s|
        was_archived = s.archived?
        if s.update(archived: false)
          count += 1
          changed_ids << s.id if was_archived
        end
      end
      if changed_ids.any? && changed_ids.size <= UndoActionService::MAX_BULK_IDS
        set_undo_flash(
          action: "admin_tax_submissions_bulk_unarchive",
          data: { ids: changed_ids },
          return_to: safe_return_path(admin_tax_submissions_path)
        )
      end
      redirect_back fallback_location: admin_tax_submissions_path, status: :see_other, notice: "Successfully unarchived #{count} #{'submission'.pluralize(count)}."
    when "destroy"
      count = submissions.count
      submissions.destroy_all
      redirect_back fallback_location: admin_tax_submissions_path, status: :see_other, notice: "Successfully deleted #{count} #{'submission'.pluralize(count)}."
    else
      redirect_back fallback_location: admin_tax_submissions_path, status: :see_other, alert: "Invalid action."
    end
  end

  private

  def authorize_superadmin!
    unless current_user&.role == 'superadmin'
      redirect_to root_path, alert: "Access rejected. Superadmin privileges required."
    end
  end

  def set_tax_submission
    @tax_submission = TaxSubmission.find_by(id: params[:id])

    unless @tax_submission
      respond_to do |format|
        format.html { redirect_to admin_tax_submissions_path, alert: "Submission not found." }
        format.js   { render js: "alert('Submission not found.');" }
      end
    end
  end


  def tax_submission_params
    params.require(:tax_submission).permit(:reviewed, :processed, :archived)
  end

  def sanitize_safe_redirect(url_string, fallback = admin_tax_submissions_path)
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
