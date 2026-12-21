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

    # Existing user now sees both companies in company switcher and has full Admin edit access on Meridian
    get companies_path(id: @company.slug)
    assert_response :success
    assert_select "#company-switcher-dropdown", count: 1
    assert_select "#current-company-role-badge", text: "Admin"
    assert_select "#company-member-readonly-banner", count: 0
    assert_select "#company-editor-scope-banner", count: 0
    assert_select "#update-company-btn-top", count: 1
    assert_select "#company-info-fieldset:not([disabled])", count: 1
    assert_select "#company-identifiers-fieldset:not([disabled])", count: 1
    assert_select "#company_members_count", text: /2 members/
    assert_select "#company-members-list .co-team-name", text: /Elena Cruz/
    assert_select "#company-members-list .co-team-name", text: /Carlos Mendoza/
    assert_select "form#company-invite-form", count: 1 # Admin can invite Editor/Member teammates
    assert_select "#company_invitation_role option[value='admin']", count: 0 # Admin cannot invite other Admins
    assert_select "#company_invitation_role option[value='editor']", count: 1
    assert_select "#company_invitation_role option[value='member']", count: 1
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

    # Owner promotes member to admin (notifying the member), then cannot assign "owner" via role update
    sign_in @owner
    assert_difference -> { @existing_user.notifications.where(action: "company_member_role_updated").count }, 1 do
      patch company_membership_path(@company, membership), params: { company_membership: { role: "admin" } }
    end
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

  test "enforces role-based company profile editing permissions across Owner, Admin, Editor, and Member" do
    @company.update!(
      website: "https://meridian.example.com",
      tax_id_type: "TIN",
      tax_id_number: "123-456-789-000",
      gln: "4800001000011"
    )

    admin_user = @existing_user
    editor_user = User.create!(
      name: "Sofia Reyes",
      email: "editor_role_#{SecureRandom.hex(4)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    member_user = User.create!(
      name: "Lucas Bautista",
      email: "member_role_#{SecureRandom.hex(4)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )

    admin_membership = @company.company_memberships.create!(user: admin_user, role: "admin", invited_by: @owner)
    editor_membership = @company.company_memberships.create!(user: editor_user, role: "editor", invited_by: @owner)
    member_membership = @company.company_memberships.create!(user: member_user, role: "member", invited_by: @owner)

    # 1. Admin can edit both Company Information AND Legal/Tax Identifiers, sees Edit Profile in visitor view,
    #    and can toggle Editor <-> Member roles, but CANNOT escalate to Admin, touch Owner/other Admins, or delete company
    sign_in admin_user
    get edit_company_path(@company)
    assert_redirected_to companies_path(id: @company.slug)

    get company_path(@company)
    assert_response :success
    assert_select "#visitor-note", count: 1
    assert_select "#visitor-edit-profile-btn[href=?]", companies_path(id: @company.slug), count: 1

    # Admin cannot self-recommend their own company
    assert_no_difference -> { Recommendation.count } do
      post company_recommendations_path(@company), params: { recommendation: { text: "Admin self praise" } }
    end
    assert_match(/cannot write a recommendation for your own company/i, flash[:alert])

    patch company_path(@company), params: {
      company: {
        website: "https://meridian-updated.example.com",
        tax_id_number: "999-888-777-000"
      }
    }
    assert_redirected_to companies_path(id: @company.slug)
    @company.reload
    assert_equal "https://meridian-updated.example.com", @company.website
    assert_equal "999-888-777-000", @company.tax_id_number

    # Admin can promote Member to Editor (with notification), but CANNOT promote anyone to Admin or invite an Admin
    assert_difference -> { member_user.notifications.where(action: "company_member_role_updated").count }, 1 do
      patch company_membership_path(@company, member_membership), params: { company_membership: { role: "editor" } }
    end
    assert_equal "editor", member_membership.reload.role

    patch company_membership_path(@company, member_membership), params: { company_membership: { role: "admin" } }
    assert_equal "editor", member_membership.reload.role
    assert_match(/Only the company owner can assign the Admin role/i, flash[:alert])

    assert_no_difference -> { CompanyInvitation.count } do
      post company_invitations_path(@company), params: {
        company_invitation: { email: "newadmin@example.com", role: "admin" }
      }
    end
    assert_match(/Only the company owner can invite users as Admin/i, flash[:alert])

    # Revert member_membership back to member for remaining assertions
    patch company_membership_path(@company, member_membership), params: { company_membership: { role: "member" } }
    assert_equal "member", member_membership.reload.role

    # Admin cannot delete the company
    assert_no_difference -> { Company.count } do
      delete company_path(@company)
    end
    assert_match(/Only the company owner can delete this company/i, flash[:alert])
    sign_out admin_user

    # 2. Editor can edit Company Information & logo, sees locked Identifiers card, and server blocks identifier tampering
    sign_in editor_user
    get companies_path(id: @company.slug)
    assert_response :success
    assert_select "#current-company-role-badge", text: "Editor"
    assert_select "#company-editor-scope-banner", count: 1
    assert_select "#company-member-readonly-banner", count: 0
    assert_select "#update-company-btn-top", count: 1
    assert_select "#company-info-fieldset:not([disabled])", count: 1
    assert_select "#company-identifiers-fieldset[disabled]", count: 1
    assert_select "#company-identifiers-readonly-badge", text: /Owners & Admins only/
    assert_select "#company-invite-form", count: 0
    assert_select "#company-role-permissions-guide", count: 1

    get company_path(@company)
    assert_response :success
    assert_select "#visitor-note", count: 1
    assert_select "#visitor-edit-profile-btn[href=?]", companies_path(id: @company.slug), count: 1

    # Editor updates Company Information cleanly
    patch company_path(@company), params: {
      company: {
        description: "Updated advisory overview by Editor",
        phone: "+63 2 8123 4567"
      }
    }
    assert_redirected_to companies_path(id: @company.slug)
    @company.reload
    assert_equal "Updated advisory overview by Editor", @company.description
    assert_equal "+63 2 8123 4567", @company.phone

    # Editor attempting to tamper with Legal/Tax Identifiers via forged PATCH is blocked server-side
    patch company_path(@company), params: {
      company: {
        description: "Tampered attempt",
        tax_id_number: "000-000-000-000",
        gln: "9999999999999"
      }
    }
    assert_redirected_to companies_path(id: @company.slug)
    assert_match(/Only company Owners and Admins can edit legal and tax identifiers/i, flash[:alert])
    @company.reload
    assert_equal "999-888-777-000", @company.tax_id_number
    assert_equal "4800001000011", @company.gln
    assert_equal "Updated advisory overview by Editor", @company.description

    # Editor cannot manage team, roles, or announcements
    patch company_membership_path(@company, member_membership), params: { company_membership: { role: "editor" } }
    assert_equal "member", member_membership.reload.role
    get company_announcements_path(manage: "1")
    assert_redirected_to company_announcements_path
    sign_out editor_user

    # 3. Member (View Only) sees strictly read-only UI and is blocked from all edit routes and mutations
    sign_in member_user
    get companies_path(id: @company.slug)
    assert_response :success
    assert_select "#current-company-role-badge", text: "Member"
    assert_select "#company-member-readonly-banner", count: 1
    assert_select "#update-company-btn-top", count: 0
    assert_select "#profile_image_input", count: 0
    assert_select "#image-preview-wrapper[role='button']", count: 0
    assert_select "#company-info-fieldset[disabled]", count: 1
    assert_select "#company-identifiers-fieldset[disabled]", count: 1
    assert_select "#company-info-readonly-badge", text: /Read-only/
    assert_select "#company-identifiers-readonly-badge", text: /Owners & Admins only/
    assert_select "#company-invite-form", count: 0

    # Visitor view for Member shows visitor mode banner, hides Edit Profile button, and blocks self-recommendations
    get company_path(@company)
    assert_response :success
    assert_select "#visitor-note", count: 1
    assert_select "#visitor-edit-profile-btn", count: 0
    assert_no_difference -> { Recommendation.count } do
      post company_recommendations_path(@company), params: { recommendation: { text: "Member self praise" } }
    end

    # Direct edit and PATCH requests are strictly denied
    get edit_company_path(@company)
    assert_redirected_to companies_path(id: @company.slug)
    assert_match(/Not authorized/i, flash[:alert])

    patch company_path(@company), params: { company: { name: "Hijacked By Member" } }
    assert_redirected_to companies_path(id: @company.slug)
    assert_match(/Not authorized/i, flash[:alert])
    assert_not_equal "Hijacked By Member", @company.reload.name
    sign_out member_user

    # 4. Admin cannot revoke an Owner's pending Admin invitation, while Owner can
    sign_in @owner
    post company_invitations_path(@company), params: {
      company_invitation: { email: "owner_admin_invite@example.com", role: "admin" }
    }
    admin_invite = CompanyInvitation.find_by!(email: "owner_admin_invite@example.com")
    sign_out @owner

    sign_in admin_user
    delete company_invitation_path(@company, admin_invite)
    assert_equal "pending", admin_invite.reload.status
    assert_match(/Only the company owner can manage Admin invitations/i, flash[:alert])

    # Admin also cannot remove or change role of another Admin
    second_admin = @outsider
    second_admin_membership = @company.company_memberships.create!(user: second_admin, role: "admin", invited_by: @owner)
    patch company_membership_path(@company, second_admin_membership), params: { company_membership: { role: "member" } }
    assert_equal "admin", second_admin_membership.reload.role
    assert_no_difference -> { @company.company_memberships.count } do
      delete company_membership_path(@company, second_admin_membership)
    end
    sign_out admin_user

    # Owner can demote an Admin to Editor and revoke the pending Admin invitation
    sign_in @owner
    patch company_membership_path(@company, admin_membership), params: { company_membership: { role: "editor" } }
    assert_equal "editor", admin_membership.reload.role
    delete company_invitation_path(@company, admin_invite)
    assert_equal "revoked", admin_invite.reload.status
  end
end
