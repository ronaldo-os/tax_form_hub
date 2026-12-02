class ApplicationController < ActionController::Base
  before_action :custom_auth_redirect

  before_action :configure_permitted_parameters, if: :devise_controller?
  before_action :set_flash_from_resource_errors, if: :devise_controller?
  allow_browser versions: :modern

  protected

  def custom_auth_redirect
    return if devise_controller?  # allow login/signup pages
    return if user_signed_in?     # allow logged-in users

    if request.path == "/" || request.path == root_path
      # If visiting home page → go to LOGIN
      redirect_to new_user_session_path,
                  alert: "Please sign in to continue."
    else
      # All other pages → go to SIGN UP
      redirect_to new_user_registration_path,
                  alert: "You need to sign up before continuing."
    end
  end

  def configure_permitted_parameters
    devise_parameter_sanitizer.permit(:sign_up, keys: [:company_name, :currency])
    devise_parameter_sanitizer.permit(:account_update, keys: [:company_name, :currency])
  end

  def set_flash_from_resource_errors
    if defined?(resource) && resource&.errors.present?
      flash.now[:alert] = resource.errors.full_messages.join(", ")
    end
  end

  helper_method :store_back_url

  def store_back_url(key = :back_url)
    return if request.referrer.blank?

    referrer_path = URI.parse(request.referrer).path rescue nil
    return if referrer_path == request.path

    session[key] = request.referrer
  end

  # Logout → login
  def after_sign_out_path_for(resource_or_scope)
    new_user_session_path
  end

  def set_undo_flash(action:, data:, return_to: nil, label: "Undo", now: false)
    return nil unless user_signed_in?

    resolved_return = UndoActionService.sanitize_return_path(return_to.presence || safe_return_path(root_path))
    token = UndoActionService.generate_token(
      user: current_user,
      action: action,
      data: data,
      return_to: resolved_return
    )
    return nil if token.blank?

    target_flash = now ? flash.now : flash
    target_flash[:undo_token] = token
    target_flash[:undo_label] = label
    token
  end

  def safe_return_path(fallback = root_path)
    raw = request.referer.to_s.strip
    return fallback if raw.blank? || raw.start_with?("//")

    uri = URI.parse(raw)
    return fallback if uri.host.present? && uri.host != request.host

    path = uri.path.presence
    return fallback unless path&.start_with?("/") && !path.start_with?("//")

    uri.query.present? ? "#{path}?#{uri.query}" : path
  rescue URI::InvalidURIError
    fallback
  end
end
