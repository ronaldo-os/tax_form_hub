# frozen_string_literal: true

class UndosController < ApplicationController
  before_action :authenticate_user!
  rate_limit to: 30, within: 1.minute, by: -> { current_user&.id || request.remote_ip }, with: -> {
    redirect_to safe_return_path(root_path), status: :see_other, alert: "Too many undo requests. Please wait a moment and try again."
  }

  def create
    consumed_jtis = Array(session[:consumed_undo_jtis])
    result = UndoActionService.perform!(
      token: params[:token],
      user: current_user,
      consumed_jtis: consumed_jtis
    )

    if result.consumed_jti.present?
      updated_jtis = (consumed_jtis + [result.consumed_jti]).uniq.last(UndoActionService::MAX_SESSION_JTIS)
      session[:consumed_undo_jtis] = updated_jtis
    end

    fallback = safe_return_path(root_path)
    target_path = if result.return_to.present?
                    UndoActionService.sanitize_return_path(result.return_to, fallback: fallback)
                  else
                    fallback
                  end

    if result.success?
      redirect_to target_path, status: :see_other, notice: result.message
    else
      redirect_to target_path, status: :see_other, alert: result.message
    end
  end
end
