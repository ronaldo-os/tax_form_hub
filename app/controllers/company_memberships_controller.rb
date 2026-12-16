# frozen_string_literal: true

class CompanyMembershipsController < ApplicationController
  before_action :set_company
  before_action :set_membership

  # PATCH /companies/:company_id/memberships/:id
  def update
    unless @company.owner?(current_user)
      redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                  status: :see_other,
                  alert: "Not authorized. Only the company owner can change member roles."
      return
    end

    if @membership.owner?
      redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                  status: :see_other,
                  alert: "The company owner's role cannot be changed."
      return
    end

    new_role = params.dig(:company_membership, :role).to_s.strip.downcase
    unless CompanyMembership::ASSIGNABLE_ROLES.include?(new_role)
      redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                  status: :see_other,
                  alert: "Invalid role selected."
      return
    end

    if @membership.update(role: new_role)
      redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                  status: :see_other,
                  notice: "Updated #{@membership.user.display_name}'s role to #{@membership.role_label}."
    else
      redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                  status: :see_other,
                  alert: @membership.errors.full_messages.first || "Could not update member role."
    end
  end

  # DELETE /companies/:company_id/memberships/:id
  def destroy
    if @membership.owner?
      redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                  status: :see_other,
                  alert: "The company owner cannot be removed."
      return
    end

    leaving_self = (@membership.user_id == current_user.id)
    unless leaving_self || can_remove_membership?(@membership)
      redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                  status: :see_other,
                  alert: "You are not authorized to remove this team member."
      return
    end

    removed_user = @membership.user
    @membership.destroy!

    if removed_user && removed_user.company_id == @company.id
      next_company = removed_user.accessible_companies.first
      removed_user.update_column(:company_id, next_company&.id)
    end

    if leaving_self
      next_target = current_user.accessible_companies.exists? ? companies_path : root_path
      redirect_to next_target,
                  status: :see_other,
                  notice: "You have left #{@company.name}."
    else
      NotificationService.notify_company_member_removed(
        company: @company,
        removed_user: removed_user,
        remover: current_user
      )
      redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                  status: :see_other,
                  notice: "Removed #{removed_user&.display_name || 'member'} from #{@company.name}."
    end
  end

  private

  def set_company
    @company = Company.active.find_by(slug: params[:company_id]) || Company.active.find_by(id: params[:company_id])
    unless @company
      redirect_to companies_path, status: :see_other, alert: "Company not found."
      nil
    end
  end

  def set_membership
    @membership = @company.company_memberships.includes(:user).find_by(id: params[:id])
    unless @membership
      redirect_to companies_path(id: @company.slug, anchor: "company-team-section"),
                  status: :see_other,
                  alert: "Team member not found."
      nil
    end
  end

  def can_remove_membership?(membership)
    return false if membership.owner?
    return true if @company.owner?(current_user)

    @company.manager?(current_user) && membership.member?
  end
end
