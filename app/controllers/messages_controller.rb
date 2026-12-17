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
  end
end
