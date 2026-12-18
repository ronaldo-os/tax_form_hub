# frozen_string_literal: true

class MessagesController < ApplicationController
  include HttpCaching

  ALLOWED_FILTERS = %w[all unread sales purchases].freeze

  before_action :disable_cache_headers, only: [:index]
  before_action -> { store_back_url(:messages_back_url) }, only: [:index]

  def index
    @filter = ALLOWED_FILTERS.include?(params[:filter].to_s) ? params[:filter].to_s : "all"
    @query = params[:q].to_s.strip

    result = InvoiceConversationInbox.for_user(
      current_user,
      filter: @filter,
      query: @query
    )
    @threads = result[:threads]
    @counts = result[:counts]

    visible_announcements_scope = CompanyAnnouncement.visible_to(current_user)
    @total_announcements_count = visible_announcements_scope.count
    @recent_announcements = visible_announcements_scope
                              .includes(:company)
                              .ordered_feed
                              .limit(3)
                              .to_a
    recent_ids = @recent_announcements.map(&:id)
    @read_announcement_ids = if recent_ids.any?
                               CompanyAnnouncementRead.where(user_id: current_user.id, company_announcement_id: recent_ids)
                                                      .pluck(:company_announcement_id)
                                                      .to_set
                             else
                               Set.new
                             end
    @can_manage_announcements = current_user.manageable_companies.exists?
  end
end
