# frozen_string_literal: true

class CompanyAnnouncementsController < ApplicationController
  include HttpCaching

  MAX_ANNOUNCEMENTS_PER_HOUR = 20
  ALLOWED_FILTERS = %w[all unread company partners pinned].freeze

  before_action :disable_cache_headers, only: [:index, :edit]
  before_action -> { store_back_url(:messages_back_url) }, only: [:index]
  before_action :set_manageable_announcement, only: [:edit, :update, :destroy, :toggle_pin]
  before_action :enforce_create_rate_limit!, only: [:create]

  def index
    @manageable_companies = current_user.manageable_companies.order(:created_at).to_a
    if params[:manage].to_s == "1" && @manageable_companies.empty?
      redirect_to company_announcements_path,
                  status: :see_other,
                  alert: "Not authorized. Only company owners and admins can manage announcements."
      return
    end

    @manage_mode = params[:manage].to_s == "1" && @manageable_companies.any?
    @selected_company = resolve_selected_company(@manageable_companies)
    @open_composer = @manage_mode || (params[:new].to_s == "1" && @manageable_companies.any?)
    @query = params[:q].to_s.strip

    if @manage_mode
      load_management_context
    else
      load_feed_context
    end
  end

  def create
    target_company = resolve_authorized_company_for_write(announcement_params[:company_id])
    unless target_company
      redirect_to company_announcements_path,
                  status: :see_other,
                  alert: "Not authorized. Only company owners and admins can publish announcements."
      return
    end

    @announcement = target_company.company_announcements.build(
      author: current_user,
      author_name: current_user.display_name,
      title: announcement_params[:title],
      body: announcement_params[:body],
      audience: announcement_params[:audience],
      category: announcement_params[:category],
      pinned: ActiveModel::Type::Boolean.new.cast(announcement_params[:pinned]),
      published_at: Time.current
    )

    if @announcement.save
      @announcement.mark_read_by!(current_user)
      current_user.reset_unread_notifications_count!
      NotificationService.notify_company_announcement_published(@announcement)

      redirect_to post_mutation_redirect_path(target_company, anchor: "company_announcement_#{@announcement.id}"),
                  status: :see_other,
                  notice: "Announcement published for #{target_company.name}."
    else
      redirect_to post_mutation_redirect_path(target_company, fallback_new: true),
                  status: :see_other,
                  alert: @announcement.errors.full_messages.first || "Unable to publish announcement."
    end
  end

  def edit
    @from_manage = params[:manage].to_s == "1"
  end

  def update
    attrs = {
      title: announcement_params[:title],
      body: announcement_params[:body],
      audience: announcement_params[:audience],
      category: announcement_params[:category],
      pinned: ActiveModel::Type::Boolean.new.cast(announcement_params[:pinned])
    }

    if @announcement.update(attrs)
      redirect_to post_mutation_redirect_path(@announcement.company, anchor: "company_announcement_#{@announcement.id}"),
                  status: :see_other,
                  notice: "Announcement updated."
    else
      @from_manage = params[:manage].to_s == "1"
      flash.now[:alert] = @announcement.errors.full_messages.first || "Unable to update announcement."
      render :edit, status: :unprocessable_entity
    end
  end

  def toggle_pin
    @announcement.update!(pinned: !@announcement.pinned?)
    label = @announcement.pinned? ? "Announcement pinned to top." : "Announcement unpinned."

    redirect_to post_mutation_redirect_path(@announcement.company, anchor: "company_announcement_#{@announcement.id}"),
                status: :see_other,
                notice: label
  end

  def destroy
    company = @announcement.company
    Notification.where(notifiable_type: "CompanyAnnouncement", notifiable_id: @announcement.id).delete_all
    @announcement.destroy!
    current_user.reset_unread_notifications_count!

    redirect_to post_mutation_redirect_path(company),
                status: :see_other,
                notice: "Announcement deleted."
  end

  def mark_read
    announcement = CompanyAnnouncement.visible_to(current_user).find_by(id: params[:id])
    unless announcement
      redirect_to company_announcements_path, status: :see_other, alert: "Announcement not found."
      return
    end

    announcement.mark_read_by!(current_user)
    current_user.notifications
                .unread
                .where(action: "company_announcement_published", notifiable_type: "CompanyAnnouncement", notifiable_id: announcement.id)
                .update_all(read_at: Time.current, updated_at: Time.current)
    current_user.reset_unread_notifications_count!

    redirect_to company_announcements_path(
      filter: params[:filter].presence,
      q: params[:q].presence,
      anchor: "company_announcement_#{announcement.id}"
    ), status: :see_other
  end

  def mark_all_read
    CompanyAnnouncement.mark_all_read_for!(current_user)
    current_user.notifications
                .unread
                .where(action: "company_announcement_published")
                .update_all(read_at: Time.current, updated_at: Time.current)
    current_user.reset_unread_notifications_count!

    redirect_to company_announcements_path(filter: params[:filter].presence, q: params[:q].presence),
                status: :see_other,
                notice: "All announcements marked as read."
  end

  private

  def load_feed_context
    @filter = ALLOWED_FILTERS.include?(params[:filter].to_s) ? params[:filter].to_s : "all"

    member_cids = CompanyAnnouncement.member_company_ids_for(current_user)
    partner_cids = CompanyAnnouncement.partner_company_ids_for(current_user, member_cids)
    @member_company_ids_set = member_cids.to_set

    all_visible = CompanyAnnouncement.visible_to(current_user)
                                     .includes(:author, company: { profile_image_attachment: :blob })
                                     .ordered_feed
                                     .to_a

    visible_ids = all_visible.map(&:id)
    @read_announcement_ids = if visible_ids.any?
                               CompanyAnnouncementRead.where(user_id: current_user.id, company_announcement_id: visible_ids)
                                                      .pluck(:company_announcement_id)
                                                      .to_set
                             else
                               Set.new
                             end

    @counts = {
      all: all_visible.size,
      unread: all_visible.count { |a| !@read_announcement_ids.include?(a.id) },
      company: all_visible.count { |a| @member_company_ids_set.include?(a.company_id) },
      partners: all_visible.count { |a| partner_cids.include?(a.company_id) && !@member_company_ids_set.include?(a.company_id) },
      pinned: all_visible.count(&:pinned?)
    }

    filtered = case @filter
               when "unread"
                 all_visible.reject { |a| @read_announcement_ids.include?(a.id) }
               when "company"
                 all_visible.select { |a| @member_company_ids_set.include?(a.company_id) }
               when "partners"
                 all_visible.select { |a| partner_cids.include?(a.company_id) && !@member_company_ids_set.include?(a.company_id) }
               when "pinned"
                 all_visible.select(&:pinned?)
               else
                 all_visible
               end

    @announcements = apply_search_filter(filtered, @query)
  end

  def load_management_context
    @filter = "all"
    managed_ids = @manageable_companies.map(&:id)
    @company_filter_slug = params[:company_id].to_s.strip.presence
    scoped_company_ids = if @company_filter_slug.present? && @selected_company.present?
                           [ @selected_company.id ]
                         else
                           managed_ids
                         end

    managed_list = CompanyAnnouncement.where(company_id: scoped_company_ids)
                                      .includes(:author, company: { profile_image_attachment: :blob })
                                      .ordered_feed
                                      .to_a
    ann_ids = managed_list.map(&:id)
    @reader_counts_by_id = if ann_ids.any?
                             CompanyAnnouncementRead.where(company_announcement_id: ann_ids)
                                                    .group(:company_announcement_id)
                                                    .count
                           else
                             {}
                           end
    @member_company_ids_set = managed_ids.to_set
    @read_announcement_ids = ann_ids.to_set
    @counts = {
      all: managed_list.size,
      unread: 0,
      company: managed_list.size,
      partners: 0,
      pinned: managed_list.count(&:pinned?)
    }
    @announcements = apply_search_filter(managed_list, @query)
  end

  def apply_search_filter(records, raw_query)
    return records if raw_query.blank?

    q_down = raw_query.downcase
    records.select do |a|
      a.title.to_s.downcase.include?(q_down) ||
        a.body.to_s.downcase.include?(q_down) ||
        a.company&.name.to_s.downcase.include?(q_down) ||
        a.display_author_name.to_s.downcase.include?(q_down)
    end
  end

  def set_manageable_announcement
    @announcement = CompanyAnnouncement.includes(:company).find_by(id: params[:id])
    unless @announcement && @announcement.manageable_by?(current_user)
      redirect_to company_announcements_path,
                  status: :see_other,
                  alert: "Not authorized. Only company owners and admins can manage announcements."
      nil
    end
  end

  def enforce_create_rate_limit!
    bucket = Time.current.to_i / 3600
    cache_key = "company_announcement_rate:user:#{current_user.id}:#{bucket}"
    current_count = Rails.cache.read(cache_key).to_i

    if current_count >= MAX_ANNOUNCEMENTS_PER_HOUR
      redirect_to company_announcements_path(manage: params[:manage].presence),
                  status: :see_other,
                  alert: "You have reached the hourly announcement limit. Please try again later."
      return
    end

    Rails.cache.write(cache_key, current_count + 1, expires_in: 65.minutes)
  end

  def announcement_params
    params.fetch(:company_announcement, {}).permit(:company_id, :title, :body, :audience, :category, :pinned)
  end

  def resolve_selected_company(manageable_companies)
    return nil if manageable_companies.empty?

    target_param = params[:company_id].to_s.strip
    if target_param.present?
      matched = manageable_companies.find { |c| c.slug == target_param || c.id.to_s == target_param }
      return matched if matched
    end

    manageable_companies.find { |c| c.id == current_user.company_id } || manageable_companies.first
  end

  def resolve_authorized_company_for_write(raw_company_id)
    manageable = current_user.manageable_companies
    candidate = if raw_company_id.present?
                  manageable.find_by(id: raw_company_id) || manageable.find_by(slug: raw_company_id.to_s)
                elsif current_user.company_id.present?
                  manageable.find_by(id: current_user.company_id) || manageable.first
                else
                  manageable.first
                end
    return nil unless candidate && candidate.manager?(current_user)

    candidate
  end

  def post_mutation_redirect_path(company, anchor: nil, fallback_new: false)
    if params[:manage].to_s == "1"
      company_announcements_path(manage: "1", company_id: params[:company_filter].presence, anchor: anchor)
    elsif fallback_new
      company_announcements_path(new: "1", company_id: company&.slug)
    else
      company_announcements_path(anchor: anchor)
    end
  end
end
