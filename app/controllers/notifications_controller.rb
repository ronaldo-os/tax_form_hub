class NotificationsController < ApplicationController
  before_action :authenticate_user!
  before_action :set_notification, only: [:mark_as_read, :mark_as_unread, :destroy, :click]
  before_action :set_summary_counts, only: [:index]
  before_action -> { store_back_url(:notifications_back_url) }, only: [:index]

  def index
    load_notifications

    respond_to do |format|
      format.html
      format.turbo_stream
      format.json { render json: @notifications }
    end
  end

  def dropdown
    render partial: "layouts/notification_dropdown", locals: { user: current_user }
  end

  def mark_as_read
    was_unread = @notification.unread?
    @notification.mark_as_read!
    current_user.reload
    set_summary_counts

    if was_unread && @notification.read?
      @undo_notice = "Notification marked as read."
      @undo_token = set_undo_flash(
        action: "notification_mark_read",
        data: { id: @notification.id },
        return_to: safe_return_path(notifications_path),
        now: request.format.turbo_stream? || request.format.json?
      )
    end

    respond_to do |format|
      format.turbo_stream
      format.json { render json: { success: true, unread_count: @unread_count } }
      format.html do
        flash[:notice] = @undo_notice if @undo_notice.present?
        redirect_back fallback_location: notifications_path
      end
    end
  end

  def mark_as_unread
    previous_read_at = @notification.read_at
    @notification.mark_as_unread!
    current_user.reload
    set_summary_counts

    if previous_read_at.present? && @notification.unread?
      @undo_notice = "Notification marked as unread."
      @undo_token = set_undo_flash(
        action: "notification_mark_unread",
        data: { id: @notification.id, read_at: previous_read_at },
        return_to: safe_return_path(notifications_path),
        now: request.format.turbo_stream? || request.format.json?
      )
    end

    respond_to do |format|
      format.turbo_stream
      format.json { render json: { success: true, unread_count: @unread_count } }
      format.html do
        flash[:notice] = @undo_notice if @undo_notice.present?
        redirect_back fallback_location: notifications_path
      end
    end
  end

  def destroy
    snapshot = notification_snapshot(@notification)
    @notification.destroy
    current_user.reload
    set_summary_counts

    @undo_notice = "Notification deleted."
    @undo_token = set_undo_flash(
      action: "notification_destroy",
      data: { notification: snapshot },
      return_to: safe_return_path(notifications_path),
      now: request.format.turbo_stream? || request.format.json?
    )

    respond_to do |format|
      format.turbo_stream
      format.json { render json: { success: true } }
      format.html { redirect_back fallback_location: notifications_path, notice: "Notification deleted." }
    end
  end

  def mark_all_as_read
    target_scope = current_user.notifications.unread
    category = params[:category]
    if category.present? && %w[invoices taxes system].include?(category)
      target_scope = target_scope.where(category: category)
    end

    unread_ids = target_scope.pluck(:id)
    target_scope.update_all(read_at: Time.current, updated_at: Time.current)
    current_user.reload
    set_summary_counts
    load_notifications

    if unread_ids.any? && unread_ids.size <= UndoActionService::MAX_BULK_IDS
      @undo_notice = "Notifications marked as read."
      @undo_token = set_undo_flash(
        action: "notifications_mark_all_read",
        data: { ids: unread_ids },
        return_to: safe_return_path(notifications_path),
        now: request.format.turbo_stream? || request.format.json?
      )
    end

    respond_to do |format|
      format.turbo_stream { render :bulk_action }
      format.json { render json: { success: true, unread_count: @unread_count } }
      format.html { redirect_back fallback_location: notifications_path, notice: "Notifications marked as read." }
    end
  end

  def bulk_action
    action_type = params[:bulk_action]
    ids = Array(params[:notification_ids]).map(&:to_i).reject(&:zero?)
    scoped_notifs = current_user.notifications.where(id: ids)
    affected_count = scoped_notifs.count

    if scoped_notifs.any?
      case action_type
      when "mark_read"
        unread_ids = scoped_notifs.where(read_at: nil).pluck(:id)
        scoped_notifs.where(read_at: nil).update_all(read_at: Time.current, updated_at: Time.current)
        if unread_ids.any? && unread_ids.size <= UndoActionService::MAX_BULK_IDS
          @undo_notice = "Marked #{unread_ids.size} #{'notification'.pluralize(unread_ids.size)} as read."
          @undo_token = set_undo_flash(
            action: "notifications_bulk_mark_read",
            data: { ids: unread_ids },
            return_to: safe_return_path(notifications_path),
            now: request.format.turbo_stream? || request.format.json?
          )
        end
      when "mark_unread"
        read_entries = scoped_notifs.where.not(read_at: nil).pluck(:id, :read_at)
        scoped_notifs.where.not(read_at: nil).update_all(read_at: nil, updated_at: Time.current)
        if read_entries.any? && read_entries.size <= UndoActionService::MAX_BULK_IDS
          @undo_notice = "Marked #{read_entries.size} #{'notification'.pluralize(read_entries.size)} as unread."
          @undo_token = set_undo_flash(
            action: "notifications_bulk_mark_unread",
            data: { entries: read_entries },
            return_to: safe_return_path(notifications_path),
            now: request.format.turbo_stream? || request.format.json?
          )
        end
      when "destroy"
        snapshots = scoped_notifs.to_a.map { |n| notification_snapshot(n) }
        scoped_notifs.destroy_all
        if snapshots.any? && snapshots.size <= UndoActionService::MAX_NOTIFICATION_SNAPSHOTS
          @undo_notice = "Deleted #{snapshots.size} #{'notification'.pluralize(snapshots.size)}."
          @undo_token = set_undo_flash(
            action: "notifications_bulk_destroy",
            data: { notifications: snapshots },
            return_to: safe_return_path(notifications_path),
            now: request.format.turbo_stream? || request.format.json?
          )
        end
      end
    end

    current_user.reload
    set_summary_counts
    load_notifications

    respond_to do |format|
      format.turbo_stream
      format.json { render json: { success: true, count: affected_count } }
      format.html { redirect_back fallback_location: notifications_path, notice: "Bulk action applied successfully." }
    end
  end

  def click
    @notification.mark_as_read!
    target = @notification.target_url.presence || notifications_path
    
    # Ensure open redirect protection: only relative paths or safe local paths
    if target.start_with?("/") && !target.start_with?("//")
      redirect_to target, status: :see_other
    else
      redirect_to notifications_path, status: :see_other
    end
  end

  private

  def set_notification
    @notification = current_user.notifications.find_by(id: params[:id])
    unless @notification
      respond_to do |format|
        format.html { redirect_to notifications_path, alert: "Notification not found." }
        format.json { render json: { error: "Not found" }, status: :not_found }
        format.turbo_stream { head :not_found }
      end
    end
  end

  def set_summary_counts
    all_notifs = current_user.notifications
    cat_counts = all_notifs.group(:category).count
    @total_count = cat_counts.values.sum
    @unread_count = current_user.unread_notifications_count
    @read_count = [0, @total_count - @unread_count].max
    @invoices_count = cat_counts["invoices"].to_i
    @taxes_count = cat_counts["taxes"].to_i
    @system_count = cat_counts["system"].to_i
  end

  def load_notifications
    @tab = params[:tab].presence || "all"
    @status = params[:status].presence || "all"
    @query = params[:q].to_s.strip

    base_scope = current_user.notifications

    # Category filter
    if %w[invoices taxes system].include?(@tab)
      base_scope = base_scope.where(category: @tab)
    end

    # Read/Unread filter
    case @status
    when "unread"
      base_scope = base_scope.where(read_at: nil)
    when "read"
      base_scope = base_scope.where.not(read_at: nil)
    end

    # Search filter
    if @query.present?
      search_term = "%#{@query}%"
      base_scope = base_scope.where("title ILIKE :q OR message ILIKE :q", q: search_term)
    end

    @notifications = base_scope.includes(:actor).recent.limit(100)
  end

  def notification_snapshot(notification)
    {
      actor_id: notification.actor_id,
      notifiable_type: notification.notifiable_type,
      notifiable_id: notification.notifiable_id,
      category: notification.category,
      action: notification.action,
      title: notification.title,
      message: notification.message,
      target_url: notification.read_attribute(:target_url),
      read_at: notification.read_at,
      created_at: notification.created_at
    }
  end
end
