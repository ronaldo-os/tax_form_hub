class CompaniesController < ApplicationController
  include HttpCaching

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
      if target_company && !target_company.member?(current_user)
        redirect_to (current_user.connected_companies.include?(target_company) ? company_path(target_company) : companies_path),
                    alert: "Not authorized. Only the company owner can edit this profile."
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
    if @company.tombstoned?
      redirect_to networks_path, alert: "This company account has been deleted."
      return
    end

    @recommendations = @company.recommendations.includes(:user).order(created_at: :desc)
    @company_memberships = @company.roster_memberships
  end

  def edit
    target_company = Company.find_by(slug: params[:id]) || Company.find_by(id: params[:id])
    if target_company && target_company.owner?(current_user)
      redirect_to companies_path(id: target_company.slug)
    else
      redirect_to (target_company && current_user.connected_companies.include?(target_company) ? company_path(target_company) : companies_path),
                  alert: "Not authorized. Only the company owner can edit this profile."
    end
  end

  def new
    @company = Company.new
  end

  def create
    @company = current_user.companies.build(company_params)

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
    unless @company.owner?(current_user)
      return redirect_to (current_user.connected_companies.include?(@company) ? company_path(@company) : companies_path),
                         alert: "Not authorized. Only the company owner can edit this profile."
    end

    permitted = company_params.dup
    remove_photo = ActiveModel::Type::Boolean.new.cast(permitted.delete(:remove_profile_image))
    uploading_new_photo = permitted[:profile_image].present?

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

    unless @company.owner?(current_user)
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
    @can_edit_company = company.owner?(current_user)
    @can_manage_members = company.manager?(current_user)
    @current_membership = company.membership_for(current_user)
    @company_memberships = company.roster_memberships
    @pending_invitations = if @can_manage_members
                             company.company_invitations.pending_active.includes(:invited_by).order(created_at: :desc)
                           else
                             CompanyInvitation.none
                           end
  end

  def authorize_show
    unless @company.member?(current_user) || current_user.connected_companies.include?(@company)
      redirect_to networks_path, alert: "Access denied. You can only view companies in your network."
      nil
    end
  end

  def set_company
    @company = Company.find_by(slug: params[:id])
    unless @company
      redirect_to networks_path, alert: "Company not found."
      nil
    end
  end

  def company_params
    params.require(:company).permit(
      :name, :website, :industry, :ownership, :address, :phone,
      :description, :size, :share_capital, :registration_address,
      :email_address, :company_id_type, :company_id_number,
      :tax_id_type, :tax_id_number, :internal_identifier, :gln,
      :profile_image, :remove_profile_image, :country
    )
  end
end
