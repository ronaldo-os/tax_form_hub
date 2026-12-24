class CompaniesController < ApplicationController
  include HttpCaching

  COMPANY_INFO_PARAMS = [
    :name, :website, :industry, :ownership, :address, :phone,
    :description, :size, :share_capital, :registration_address,
    :email_address, :profile_image, :remove_profile_image, :country
  ].freeze

  COMPANY_IDENTIFIER_PARAMS = [
    :company_id_type, :company_id_number,
    :tax_id_type, :tax_id_number,
    :internal_identifier, :gln
  ].freeze

  before_action :set_company, only: [ :update, :show ]
  before_action :authorize_show, only: [ :show ]
  before_action :disable_cache_headers, only: [ :index, :show, :edit ]
  before_action -> { store_back_url(:company_back_url) }, only: [ :index ]

  def index
    @companies = current_user.accessible_companies.with_attached_profile_image.order(:created_at)
    @incoming_company_invitations = CompanyInvitation.pending_for_email(current_user.email)
                                                     .includes(:company, :invited_by)
                                                     .order(created_at: :desc)

    if @companies.empty?
      redirect_to new_company_path, notice: "Please create your first company."
      return
    end

    if params[:id].present?
      target_company = Company.find_by(slug: params[:id])
      if target_company&.tombstoned?
        redirect_to company_path(target_company), status: :see_other
        return
      end
      if target_company && !target_company.member?(current_user)
        redirect_to (current_user.connected_companies.include?(target_company) ? company_path(target_company) : companies_path),
                    alert: "Not authorized. You do not have permission to edit this company profile."
        return
      end
    end

    # Prioritize company matching the id param, then active user.company, or fallback to first accessible company
    @company = if params[:id].present?
                 @companies.find_by(slug: params[:id]) || @companies.first
               elsif current_user.company_id.present?
                 @companies.find_by(id: current_user.company_id) || @companies.first
               else
                 @companies.first
               end

    load_company_team_context(@company)

    if params[:flash_alert] == "visitor_recommendation"
      flash.now[:alert] = "You are currently in visitor view and can't write a recommendation for your own company"
    end
  end

  def show
    if @company.nil? || @company.tombstoned?
      render :unavailable, status: :gone
      return
    end

    @recommendations = @company.recommendations.includes(:user).order(created_at: :desc)
    @company_memberships = @company.roster_memberships
  end

  def edit
    target_company = Company.find_by(slug: params[:id]) || Company.find_by(id: params[:id])
    if target_company&.tombstoned?
      redirect_to company_path(target_company), status: :see_other
      return
    end

    if target_company && target_company.can_edit_profile?(current_user)
      redirect_to companies_path(id: target_company.slug)
    else
      fallback = if target_company && current_user.connected_companies.include?(target_company)
                   company_path(target_company)
                 elsif target_company&.member?(current_user)
                   companies_path(id: target_company.slug)
                 else
                   companies_path
                 end
      redirect_to fallback,
                  alert: "Not authorized. You do not have permission to edit this company profile."
    end
  end

  def new
    @company = Company.new
  end

  def create
    @company = current_user.companies.build(create_company_params)

    if @company.save
      redirect_to companies_path(id: @company.slug), notice: "Company was successfully created.", status: :see_other
    else
      @companies = current_user.accessible_companies.with_attached_profile_image.order(:created_at)
      @incoming_company_invitations = CompanyInvitation.pending_for_email(current_user.email)
                                                       .includes(:company, :invited_by)
                                                       .order(created_at: :desc)
      load_company_team_context(@company) if @company.persisted?
      render :index, status: :unprocessable_entity
    end
  end

  def update
    if @company.tombstoned?
      return redirect_to company_path(@company), status: :see_other
    end

    unless @company.can_edit_profile?(current_user)
      fallback = if current_user.connected_companies.include?(@company)
                   company_path(@company)
                 elsif @company.member?(current_user)
                   companies_path(id: @company.slug)
                 else
                   companies_path
                 end
      return redirect_to fallback,
                         alert: "Not authorized. You do not have permission to edit this company profile."
    end

    if !@company.can_edit_company_identifiers?(current_user) && attempted_restricted_identifier_change?(@company)
      return redirect_to companies_path(id: @company.slug),
                         status: :see_other,
                         alert: "Not authorized. Only company Owners and Admins can edit legal and tax identifiers."
    end

    permitted = company_params_for(@company, current_user).dup
    can_edit_info = @company.can_edit_company_info?(current_user)
    remove_photo = can_edit_info && ActiveModel::Type::Boolean.new.cast(permitted.delete(:remove_profile_image))
    uploading_new_photo = can_edit_info && permitted[:profile_image].present?

    if @company.update(permitted)
      if remove_photo && !uploading_new_photo && @company.profile_image.attached?
        @company.profile_image.purge
      end
      redirect_to companies_path(id: @company.slug), notice: "Company profile updated.", status: :see_other
    else
      @companies = current_user.accessible_companies.with_attached_profile_image.order(:created_at)
      @incoming_company_invitations = CompanyInvitation.pending_for_email(current_user.email)
                                                       .includes(:company, :invited_by)
                                                       .order(created_at: :desc)
      load_company_team_context(@company)
      render :index, status: :unprocessable_entity
    end
  end

  def destroy
    @company = Company.find_by(slug: params[:id]) || Company.find_by(id: params[:id])
    unless @company
      return redirect_to companies_path, alert: "Company not found."
    end

    unless @company.can_delete?(current_user)
      return redirect_to companies_path, alert: "Not authorized. Only the company owner can delete this company."
    end

    if @company.destroy
      redirect_to companies_path, notice: "Company deleted successfully.", status: :see_other
    else
      redirect_to companies_path,
                  alert: "Cannot delete this company because it is linked to existing invoices or financial records.",
                  status: :see_other
    end
  end

  private

  def load_company_team_context(company)
    @current_role = company.role_for(current_user)
    @current_role_label = CompanyMembership.role_label_for(@current_role)
    @is_company_owner = company.owner?(current_user)
    @can_edit_company_info = company.can_edit_company_info?(current_user)
    @can_edit_company_identifiers = company.can_edit_company_identifiers?(current_user)
    @can_edit_company = company.can_edit_profile?(current_user)
    @can_manage_members = company.can_manage_members?(current_user)
    @assignable_roles = company.assignable_roles_for(current_user)
    @current_membership = company.membership_for(current_user)
    @company_memberships = company.roster_memberships
    @pending_invitations = if @can_manage_members
                             company.company_invitations.pending_active.includes(:invited_by).order(created_at: :desc)
                           else
                             CompanyInvitation.none
                           end
  end

  def authorize_show
    return if @company.nil? || @company.tombstoned?

    unless @company.member?(current_user) || current_user.connected_companies.include?(@company)
      redirect_to networks_path, alert: "Access denied. You can only view companies in your network."
      nil
    end
  end

  def set_company
    @company = Company.find_by(slug: params[:id]) ||
               (params[:id].to_s.match?(/\A\d+\z/) ? Company.find_by(id: params[:id]) : nil)
    unless @company
      return if action_name == "show"

      redirect_to networks_path, alert: "Company not found."
      nil
    end
  end

  def attempted_restricted_identifier_change?(company)
    raw_company = params[:company]
    return false unless raw_company.is_a?(ActionController::Parameters)

    COMPANY_IDENTIFIER_PARAMS.any? do |attr|
      next false unless raw_company.key?(attr)

      raw_company[attr].to_s != company.public_send(attr).to_s
    end
  end

  def create_company_params
    params.require(:company).permit(*(COMPANY_INFO_PARAMS + COMPANY_IDENTIFIER_PARAMS))
  end

  def company_params_for(company, user)
    allowed = []
    allowed.concat(COMPANY_INFO_PARAMS) if company.can_edit_company_info?(user)
    allowed.concat(COMPANY_IDENTIFIER_PARAMS) if company.can_edit_company_identifiers?(user)
    params.require(:company).permit(*allowed)
  end
end
