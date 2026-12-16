# frozen_string_literal: true

require "test_helper"

class CompanyInvitationsAndMembershipsTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    ActionMailer::Base.deliveries.clear
    Rails.cache.clear

    @owner = User.create!(
      name: "Elena Cruz",
      email: "owner_team_#{SecureRandom.hex(4)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @company = Company.create!(
      name: "Meridian Advisory Inc",
      industry: "Consulting",
      country: "Philippines",
      user: @owner
    )
    @owner.update_column(:company_id, @company.id)

    @existing_user = User.create!(
      name: "Carlos Mendoza",
      email: "carlos_team_#{SecureRandom.hex(4)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @existing_user_company = Company.create!(
      name: "Mendoza Partners",
      country: "Philippines",
      user: @existing_user
    )
    @existing_user.update_column(:company_id, @existing_user_company.id)

    @outsider = User.create!(
      name: "Outsider User",
      email: "outsider_team_#{SecureRandom.hex(4)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @outsider_company = Company.create!(
      name: "Unrelated Corp",
      country: "Philippines",
      user: @outsider
    )
    @outsider.update_column(:company_id, @outsider_company.id)
  end

  test "company owner sees Team Members roster and invite form on /companies and can invite an existing user" do
    sign_in @owner
    get companies_path(id: @company.slug)
    assert_response :success

    assert_select "#company-team-section h2", text: "Team Members"
    assert_select "#company_members_count", text: /1 member/
    assert_select "#company-members-list .co-team-name", text: /Elena Cruz/
    assert_select "form#company-invite-form[action=?]", company_invitations_path(@company)

    # Owner invites existing user as Admin
    assert_difference -> { CompanyInvitation.count }, 1 do
      assert_difference -> { ActionMailer::Base.deliveries.size }, 1 do
        assert_difference -> { @existing_user.notifications.where(action: "company_invitation_received").count }, 1 do
          post company_invitations_path(@company), params: {
            company_invitation: {
              email: @existing_user.email,
              role: "admin"
            }
          }
        end
      end
    end

    assert_redirected_to companies_path(id: @company.slug, anchor: "company-team-section")
    follow_redirect!
    assert_response :success
    assert_select "#company-pending-invitations-list .co-team-name", text: /#{Regexp.escape(@existing_user.email)}/

    invitation = CompanyInvitation.order(:id).last
    assert_equal "pending", invitation.status
    assert_equal "admin", invitation.role
    assert_not_nil invitation.token_digest

    # Email contains review URL with raw token (and raw token is NOT stored in DB)
    mail = ActionMailer::Base.deliveries.last
    assert_equal [ @existing_user.email ], mail.to
    assert_includes mail.subject, @company.name
    raw_token = mail.text_part.body.to_s[/token=([A-Za-z0-9\-_]+)/, 1]
    assert_not_nil raw_token
    assert_not_equal raw_token, invitation.token_digest
    assert_equal CompanyInvitation.digest_token(raw_token), invitation.token_digest

    # Duplicate pending invite to same email is blocked
    assert_no_difference -> { CompanyInvitation.count } do
      post company_invitations_path(@company), params: {
        company_invitation: { email: @existing_user.email, role: "member" }
      }
    end
    assert_match(/already has a pending invitation/i, flash[:alert])

    # Token-bearing mailer refuses deliver_later so raw tokens never enter ActiveJob/Redis
    assert_raises(SecurityError) do
      CompanyInvitationMailer.invite_user(invitation, raw_token).deliver_later
    end

    sign_out @owner

    # Wrong signed-in account cannot accept someone else's invitation
    sign_in @outsider
    get review_company_invitation_path(token: raw_token)
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "same-origin", response.headers["Referrer-Policy"]
    assert_select "#accept_company_invitation_btn", count: 0

    post respond_company_invitation_path, params: { token: raw_token, decision: "accept" }
    assert_redirected_to companies_path
    assert_equal "pending", invitation.reload.status
    sign_out @outsider

    # Invited user reviews and accepts via POST
    sign_in @existing_user
    get review_company_invitation_path(token: raw_token)
    assert_response :success
    assert_select "#accept_company_invitation_btn", count: 1
    assert_select "#decline_company_invitation_btn", count: 1

    assert_difference -> { @company.company_memberships.count }, 1 do
      assert_difference -> { @owner.notifications.where(action: "company_invitation_accepted").count }, 1 do
        post respond_company_invitation_path, params: { token: raw_token, decision: "accept" }
      end
    end

    assert_redirected_to companies_path(id: @company.slug, anchor: "company-team-section")
    invitation.reload
    assert_equal "accepted", invitation.status
    assert_nil invitation.token_digest
    assert_equal @existing_user.id, invitation.accepted_by_id
    assert @company.manager?(@existing_user)

    # Single-use token cannot be replayed
    get review_company_invitation_path(token: raw_token)
    assert_response :success
    assert_includes response.body, "Invitation link unavailable"

    # Existing user now sees both companies in company switcher and views Meridian's team roster
    get companies_path(id: @company.slug)
    assert_response :success
    assert_select "#company-switcher-dropdown", count: 1
    assert_select "#company-member-readonly-banner", count: 1
    assert_select "#update-company-btn-top", count: 0
    assert_select "#company_members_count", text: /2 members/
    assert_select "#company-members-list .co-team-name", text: /Elena Cruz/
    assert_select "#company-members-list .co-team-name", text: /Carlos Mendoza/
    assert_select "form#company-invite-form", count: 1 # Admin can invite new members
  end

  test "new user invited via email registers directly into the existing company without creating a duplicate company" do
    new_email = "new_teammate_#{SecureRandom.hex(4)}@example.com"
    sign_in @owner

    post company_invitations_path(@company), params: {
      company_invitation: { email: new_email, role: "member" }
    }
    assert_redirected_to companies_path(id: @company.slug, anchor: "company-team-section")

    mail = ActionMailer::Base.deliveries.last
    raw_token = mail.text_part.body.to_s[/token=([A-Za-z0-9\-_]+)/, 1]
    assert_not_nil raw_token
    sign_out @owner

    # Unauthenticated visitor opens review page and sees Sign In + Create Account buttons
    get review_company_invitation_path(token: raw_token)
    assert_response :success
    assert_select "#sign_in_for_company_invite_btn", count: 1
    assert_select "#create_account_for_company_invite_btn", count: 1

    # Visitor opens sign-up page with company_invite_token: email pre-filled, company_name omitted
    get new_user_registration_path(company_invite_token: raw_token)
    assert_response :success
    assert_select "#company_team_invite_signup_banner", text: /#{Regexp.escape(@company.name)}/
    assert_select "input[name='user[email]'][readonly][value=?]", new_email
    assert_select "input[name='user[company_name]']", count: 0

    # Submitting sign-up joins existing company directly (no new Company row created!)
    assert_no_difference -> { Company.count } do
      assert_difference -> { User.count }, 1 do
        assert_difference -> { @company.company_memberships.count }, 1 do
          post user_registration_path, params: {
            company_invite_token: raw_token,
            user: {
              email: "tampered_other@example.com", # Must be ignored and forced to invited email server-side
              password: "Password123!@#Secure",
              password_confirmation: "Password123!@#Secure"
            }
          }
        end
      end
    end

    assert_redirected_to companies_path(id: @company.slug, anchor: "company-team-section")
    joined_user = User.find_by(email: new_email)
    assert_not_nil joined_user
    assert_nil User.find_by(email: "tampered_other@example.com")
    assert_equal @company.id, joined_user.company_id
    assert_equal "member", @company.role_for(joined_user)

    # Joined regular member can view the company roster on /companies (read-only profile, no invite form)
    follow_redirect!
    assert_response :success
    assert_select "#company-team-section #company_members_count", text: /2 members/
    assert_select "#company-invite-form", count: 0
  end

  test "owner can update member roles, resend/revoke invitations, and remove members while enforcing authorization boundaries" do
    membership = @company.company_memberships.create!(user: @existing_user, role: "member", invited_by: @owner)

    # Regular member cannot invite others or change roles
    sign_in @existing_user
    assert_no_difference -> { CompanyInvitation.count } do
      post company_invitations_path(@company), params: {
        company_invitation: { email: "anyone@example.com", role: "member" }
      }
    end
    assert_match(/Not authorized/i, flash[:alert])

    patch company_membership_path(@company, membership), params: { company_membership: { role: "admin" } }
    assert_equal "member", membership.reload.role
    sign_out @existing_user

    # Owner promotes member to admin, then cannot assign "owner" via role update
    sign_in @owner
    patch company_membership_path(@company, membership), params: { company_membership: { role: "admin" } }
    assert_equal "admin", membership.reload.role

    patch company_membership_path(@company, membership), params: { company_membership: { role: "owner" } }
    assert_equal "admin", membership.reload.role
    assert_match(/Invalid role/i, flash[:alert])

    # Owner creates, resends (rotates token), and revokes an invitation
    post company_invitations_path(@company), params: {
      company_invitation: { email: "pending_person@example.com", role: "member" }
    }
    inv = CompanyInvitation.find_by!(email: "pending_person@example.com")
    old_digest = inv.token_digest

    post resend_company_invitation_path(@company, inv)
    assert_not_equal old_digest, inv.reload.token_digest
    assert_match(/Invitation resent/i, flash[:notice])

    delete company_invitation_path(@company, inv)
    assert_equal "revoked", inv.reload.status
    assert_nil inv.token_digest

    # Owner removes member -> removed user is notified
    assert_difference -> { @company.company_memberships.count }, -1 do
      assert_difference -> { @existing_user.notifications.where(action: "company_member_removed").count }, 1 do
        delete company_membership_path(@company, membership)
      end
    end

    # Owner cannot be removed
    owner_membership = @company.membership_for(@owner)
    assert_no_difference -> { @company.company_memberships.count } do
      delete company_membership_path(@company, owner_membership)
    end
    assert_match(/owner cannot be removed/i, flash[:alert])
  end

  test "visitor view displays team members and roles without exposing personal email addresses" do
    @company.company_memberships.create!(user: @existing_user, role: "admin", invited_by: @owner)
    @outsider.networks.create!(company: @company)

    sign_in @outsider
    get company_path(@company)
    assert_response :success

    assert_select "#company-visitor-team-card", count: 1
    assert_select "#company-visitor-team-card .co-visitor-team-name", text: "Elena Cruz"
    assert_select "#company-visitor-team-card .co-visitor-team-name", text: "Carlos Mendoza"
    assert_select "#company-visitor-team-card .co-role-pill", text: "Owner"
    assert_select "#company-visitor-team-card .co-role-pill", text: "Admin"

    # Personal email addresses of team members must NOT be leaked in visitor view
    refute_includes response.body, @owner.email
    refute_includes response.body, @existing_user.email
  end

  test "account deletion cleanly removes user memberships and pending invitations without errors" do
    @company.company_memberships.create!(user: @existing_user, role: "member", invited_by: @owner)
    @company.company_invitations.create!(email: @outsider.email, role: "member", invited_by: @existing_user)

    @existing_user.permanently_delete_account!

    assert_nil User.find_by(id: @existing_user.id)
    assert_equal 1, @company.company_memberships.count
    assert @company.owner?(@owner)
    assert_nil CompanyInvitation.find_by(email: @outsider.email)&.invited_by_id
  end
end
