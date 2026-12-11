require "test_helper"

class NetworksControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @user = User.create!(email: "network_user_#{Time.now.to_i}_#{rand(1000)}@example.com", password: "Password123!@#Secure", password_confirmation: "Password123!@#Secure")
    @other_company = Company.create!(name: "Acme Corp #{rand(1000)}", industry: "Technology", website: "https://acme.com", user: User.create!(email: "acme_owner_#{Time.now.to_i}_#{rand(1000)}@example.com", password: "Password123!@#Secure"))
    sign_in @user
  end

  test "should get index" do
    get networks_url
    assert_response :success
    assert_select ".networks-page"
  end

  test "should search companies" do
    get networks_url, params: { query: "Acme" }
    assert_response :success
    assert_select "turbo-frame#search_results"
  end

  test "should add company as pending partner request and send approval email synchronously" do
    @other_company.update!(email_address: "partners@acme.example")
    ActionMailer::Base.deliveries.clear

    assert_difference("@user.networks.count", 1) do
      assert_emails 1 do
        assert_enqueued_jobs 0 do
          post "http://172.22.1.154:9007#{networks_path}", params: { company_id: @other_company.id }
        end
      end
    end
    assert_redirected_to "http://172.22.1.154:9007#{networks_path}"
    assert_includes flash[:notice], "Waiting for their approval"

    network = @user.networks.find_by!(company: @other_company)
    assert network.pending?
    assert network.approval_token_digest.present?
    refute_includes @user.reload.connected_companies, @other_company

    # Email contains both Approve and Reject links with trusted host
    sent_mail = ActionMailer::Base.deliveries.last
    assert_equal ["partners@acme.example"], sent_mail.to
    html = sent_mail.html_part.decoded
    assert_includes html, "Approve Request"
    assert_includes html, "Reject Request"
    assert_match %r{http://172\.22\.1\.154:9007/networks/requests/review\?[^"]*decision=approve}, html
    assert_match %r{http://172\.22\.1\.154:9007/networks/requests/review\?[^"]*decision=reject}, html

    # Pending request appears in Pending section, not Connected cards, and does not grant company profile access yet
    get networks_url
    assert_response :success
    assert_select "#pending_partner_requests_section #pending_network_request_#{network.id}", count: 1
    assert_select "#networks_content .network-company-card", count: 0
    assert_select "#network_cards_grid", count: 0

    get company_path(@other_company)
    assert_redirected_to networks_path
  end

  test "should remove company from network" do
    network = @user.networks.create!(company: @other_company)
    assert_difference("@user.networks.count", -1) do
      delete network_url(network)
    end
    assert_redirected_to networks_path
  end

  test "connected company cards display quick actions for invoice, quote, and tax docs" do
    @user.networks.create!(company: @other_company)

    get networks_url
    assert_response :success
    assert_select ".network-company-card .network-quick-actions", count: 1
    assert_select ".network-quick-actions a.btn-network-invoice[href='#{new_invoice_path(recipient_company_id: @other_company.id)}']", count: 1
    assert_select ".network-quick-actions a.btn-network-quote[href='#{new_invoice_path(category: "quote", recipient_company_id: @other_company.id)}']", count: 1
    assert_select ".network-quick-actions a.btn-network-tax[href='#{tax_submissions_home_path(company_id: @other_company.id, open_modal: "true")}']", count: 1
  end

  test "new invoice quick action prefills recipient company" do
    get new_invoice_url, params: { recipient_company_id: @other_company.id }
    assert_response :success
    assert_select "input#recipient_company_id[value='#{@other_company.id}']", count: 1
  end

  test "new quote quick action prefills recipient company" do
    get new_invoice_url, params: { category: "quote", recipient_company_id: @other_company.id }
    assert_response :success
    assert_select "input#recipient_company_id[value='#{@other_company.id}']", count: 1
  end

  test "submit tax docs quick action prefills company and opens modal" do
    get tax_submissions_home_url, params: { company_id: @other_company.id, open_modal: "true" }
    assert_response :success
    assert_select "input#prefill_company_id[value='#{@other_company.id}']", count: 1
    assert_select "input#open_submit_modal[value='true']", count: 1
  end

  test "renders quick filters bar and card filter metadata for connected companies" do
    @other_company.update!(industry: "Technology", ownership: "Private Limited Company", phone: "+63 917 123 4567", website: "https://acme.com")
    @user.networks.create!(company: @other_company)

    # Create an invoice so @other_company matches "With Invoices"
    Invoice.create!(
      user: @user,
      recipient_company: @other_company,
      invoice_type: "sale",
      invoice_category: "standard",
      invoice_number: "INV-NET-CUST-1",
      status: "sent"
    )

    get networks_url
    assert_response :success

    # General quick filter pills
    assert_select "#network_quick_filters_bar .network-filter-pill[data-filter='all']", count: 1
    assert_select "#network_quick_filters_bar .network-filter-pill[data-filter='recent']", count: 1
    assert_select "#network_quick_filters_bar .network-filter-pill[data-filter='with_invoices']", count: 1
    assert_select "#network_quick_filters_bar .network-filter-pill[data-filter='has_contact']", count: 1
    assert_select "#network_quick_filters_bar .network-filter-pill[data-filter='has_website']", count: 1

    # Search, industry, ownership, and sort controls
    assert_select "#network_connected_search", count: 1
    assert_select "#network_industry_filter option[value='technology']", count: 1
    assert_select "#network_ownership_filter option[value='private limited company']", count: 1
    assert_select "#network_sort_filter", count: 1

    # Card metadata attributes
    assert_select ".network-card-col[data-has-invoices='true'][data-has-contact='true'][data-has-website='true'][data-industry='technology'][data-ownership='private limited company']", count: 1
    assert_select "#network_no_filter_matches", count: 1
  end

  test "searching for an unregistered company shows invite button with prefilled company name" do
    get networks_url, params: { query: "Unregistered Partner LLC" }
    assert_response :success
    assert_select ".network-empty-search-popover .open-invite-company-modal-btn[data-company-name='Unregistered Partner LLC']", count: 1
    assert_select "#inviteCompanyModal form#invite_company_form[action='#{invite_networks_path}']", count: 1
  end

  test "inviting an unregistered company sends invitation email and redirects with notice" do
    Rails.cache.clear
    assert_enqueued_emails 1 do
      post invite_networks_url, params: {
        invite_company: {
          company_name: "New Vendor Corp",
          email: "newvendor@example.com",
          message: "Let's connect for Form 2307 submissions."
        }
      }
    end
    assert_redirected_to networks_path
    assert_includes flash[:notice], "Invitation sent to New Vendor Corp (newvendor@example.com)."
  end

  test "inviting with invalid email or own email is rejected" do
    assert_enqueued_emails 0 do
      post invite_networks_url, params: {
        invite_company: { company_name: "Bad Email Co", email: "not-an-email" }
      }
    end
    assert_redirected_to networks_path
    assert_includes flash[:alert], "valid email"

    assert_enqueued_emails 0 do
      post invite_networks_url, params: {
        invite_company: { company_name: "Self Co", email: @user.email }
      }
    end
    assert_redirected_to networks_path
    assert_includes flash[:alert], "own email"
  end

  test "inviting an already registered company email sends a pending partner approval request email" do
    @other_company.update!(email_address: "contact@acme-registered.com")
    ActionMailer::Base.deliveries.clear

    assert_difference("@user.networks.count", 1) do
      assert_emails 1 do
        assert_enqueued_jobs 0 do
          post invite_networks_url, params: {
            invite_company: {
              company_name: @other_company.name,
              email: "contact@acme-registered.com"
            }
          }
        end
      end
    end
    assert_redirected_to networks_path
    assert_includes flash[:notice], "partner approval request has been emailed"
    assert @user.networks.find_by!(company: @other_company).pending?
    refute_includes @user.reload.connected_companies, @other_company
  end

  test "invited recipient signing up via invite token prefills fields and auto-connects companies" do
    inviter_company = Company.create!(name: "Inviter HQ Corp", user: @user)
    @user.update!(company: inviter_company)

    invited_email = "invited_partner_#{Time.now.to_i}@example.com"
    token = Rails.application.message_verifier(:network_company_invite).generate(
      { inviter_id: @user.id, company_name: "Invited Partner Co", email: invited_email },
      expires_in: 14.days,
      purpose: :network_company_invite
    )

    sign_out @user
    get new_user_registration_url(invite_token: token)
    assert_response :success
    assert_select "#network_invite_signup_banner", text: /Inviter HQ Corp/
    assert_select "input[name='user[email]'][value='#{invited_email}']"
    assert_select "input[name='user[company_name]'][value='Invited Partner Co']"
    assert_select "input[name='invite_token'][value='#{token}']"

    post user_registration_url, params: {
      invite_token: token,
      user: {
        email: invited_email,
        company_name: "Invited Partner Co",
        password: "Password123!@#Secure",
        password_confirmation: "Password123!@#Secure"
      }
    }
    assert_response :redirect

    new_user = User.find_by!(email: invited_email)
    new_company = new_user.company
    assert_not_nil new_company
    assert_includes @user.reload.connected_companies, new_company
    assert_includes new_user.reload.connected_companies, inviter_company
  end

  test "networks page provides direct invite via email button and allows inviting with email only" do
    Rails.cache.clear

    get networks_url
    assert_response :success
    assert_select "button#direct_invite_company_btn.open-invite-company-modal-btn", count: 1
    assert_select "#invite_company_name:not([required])", count: 1
    assert_select "#invite_company_email[required]", count: 1

    # Searching an email directly prefills data-company-email
    get networks_url, params: { query: "directvendor@example.com" }
    assert_response :success
    assert_select ".network-empty-search-popover .open-invite-company-modal-btn[data-company-email='directvendor@example.com']", count: 1

    # Submitting email-only invitation works without company_name
    assert_enqueued_emails 1 do
      post invite_networks_url, params: {
        invite_company: {
          email: "directvendor@example.com"
        }
      }
    end
    assert_redirected_to networks_path
    assert_includes flash[:notice], "Invitation sent to directvendor@example.com."
  end

  test "expired network invite token shows expired warning banner and does not auto-connect" do
    inviter_company = Company.create!(name: "Inviter Expiry Corp", user: @user)
    @user.update!(company: inviter_company)

    expired_token = Rails.application.message_verifier(:network_company_invite).generate(
      {
        inviter_id: @user.id,
        company_name: "Expired Partner Co",
        email: "expired_partner@example.com",
        expires_at: 1.hour.ago.iso8601
      },
      expires_in: 7.days,
      purpose: :network_company_invite
    )

    sign_out @user
    get new_user_registration_url(invite_token: expired_token)
    assert_response :success
    assert_select "#network_invite_expired_banner", count: 1
    assert_select "#network_invite_signup_banner", count: 0
    assert_select "input[name='invite_token']", count: 0

    post user_registration_url, params: {
      invite_token: expired_token,
      user: {
        email: "expired_signup_#{Time.now.to_i}@example.com",
        company_name: "Expired Partner Co",
        password: "Password123!@#Secure",
        password_confirmation: "Password123!@#Secure"
      }
    }
    assert_response :redirect

    new_user = User.order(:id).last
    refute_includes @user.reload.connected_companies, new_user.company
  end

  test "reset password edit rejects expired reset tokens and allows valid tokens" do
    sign_out @user
    raw_token = @user.send(:set_reset_password_token)

    # Valid token within 1 hour renders reset password form
    get edit_user_password_url(reset_password_token: raw_token)
    assert_response :success

    # Simulate token older than Devise.reset_password_within (1 hour)
    @user.update_column(:reset_password_sent_at, 2.hours.ago)
    get edit_user_password_url(reset_password_token: raw_token)
    assert_redirected_to new_user_password_path
    assert_includes flash[:alert], "expired or is invalid"
  end

  test "inviting an email of an already-connected company notifies the user without sending an invite email" do
    @other_company.update!(email_address: "billing@connected-partner.com")
    @user.networks.create!(company: @other_company)

    # 1. Matching company email_address
    assert_no_difference("@user.networks.count") do
      assert_enqueued_emails 0 do
        post invite_networks_url, params: {
          invite_company: { email: "billing@connected-partner.com" }
        }
      end
    end
    assert_redirected_to networks_path
    assert_includes flash[:alert], "already connected"
    assert_includes flash[:alert], @other_company.name
    assert_includes flash[:alert], "billing@connected-partner.com"

    # 2. Matching owner's user email
    owner_email = @other_company.user.email
    assert_no_difference("@user.networks.count") do
      assert_enqueued_emails 0 do
        post invite_networks_url, params: {
          invite_company: { email: owner_email }
        }
      end
    end
    assert_redirected_to networks_path
    assert_includes flash[:alert], "already connected"
    assert_includes flash[:alert], @other_company.name
    assert_includes flash[:alert], owner_email

    # 3. Searching the already-connected email in the directory bar shows already-connected notice
    get networks_url, params: { query: "billing@connected-partner.com" }
    assert_response :success
    assert_select ".network-already-connected-popover", text: /already connected with #{Regexp.escape(@other_company.name)}/i
    assert_select ".network-empty-search-popover", count: 0
  end

  test "email approval link prompts unauthenticated user to log in first, then proceeds to confirmation page and approves mutually" do
    requester_company = Company.create!(name: "Requester Solutions", user: @user)
    @user.update!(company: requester_company)
    partner_owner = @other_company.user
    ActionMailer::Base.deliveries.clear

    post networks_url, params: { company_id: @other_company.id }
    network = @user.networks.find_by!(company: @other_company)
    sent_mail = ActionMailer::Base.deliveries.last
    raw_token = sent_mail.text_part.decoded[/review\?[^&\s]*token=([^\s&]+)/, 1]
    assert raw_token.present?

    # 1. Signed-out recipient clicks Approve link -> redirected to Log In (NOT Sign Up) with stored return location
    sign_out @user
    get review_network_request_url(token: raw_token, decision: "approve")
    assert_redirected_to new_user_session_path
    assert_includes flash[:notice], "Please sign in"
    assert_equal "same-origin", response.headers["Referrer-Policy"]
    assert network.reload.pending?, "Unauthenticated GET must never mutate approval state"

    # Login page shows contextual partner-request notice
    follow_redirect!
    assert_response :success
    assert_select "#partner_request_login_notice"

    # Unauthenticated POST cannot bypass login
    post respond_network_request_url, params: { token: raw_token, decision: "approve" }
    assert_redirected_to new_user_session_path
    assert network.reload.pending?

    # 2. Signing in as target company owner redirects straight back to the confirmation page
    post user_session_url, params: {
      user: { email: partner_owner.email, password: "Password123!@#Secure" }
    }
    expected_review_path = review_network_request_path(token: raw_token, decision: "approve")
    assert_redirected_to expected_review_path

    # 3. Confirmation page renders read-only with safe same-origin Referrer-Policy (prevents Chrome Origin: null 422)
    follow_redirect!
    assert_response :success
    assert_equal "same-origin", response.headers["Referrer-Policy"]
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_select "#confirm_approve_partner_btn"
    assert_select "#confirm_reject_partner_btn"
    assert network.reload.pending?, "GET must never mutate approval state"

    # 4. Confirm approval via POST -> approves mutually, invalidates token, notifies requester, redirects to /networks
    assert_enqueued_emails 1 do
      post respond_network_request_url, params: { token: raw_token, decision: "approve" }
    end
    assert_redirected_to networks_path
    assert_includes flash[:notice], "Approved partner request"

    assert network.reload.approved?
    assert_nil network.approval_token_digest
    assert_includes @user.reload.connected_companies, @other_company
    assert_includes partner_owner.reload.connected_companies, requester_company

    # 5. Replaying the token fails cleanly
    post respond_network_request_url, params: { token: raw_token, decision: "approve" }
    assert_response :unprocessable_entity
    assert_includes response.body, "unavailable"
  end

  test "email rejection link prompts login first, declines request on POST, and allows re-requesting later" do
    partner_owner = @other_company.user
    ActionMailer::Base.deliveries.clear
    post networks_url, params: { company_id: @other_company.id }
    network = @user.networks.find_by!(company: @other_company)
    sent_mail = ActionMailer::Base.deliveries.last
    raw_token = sent_mail.text_part.decoded[/review\?[^&\s]*token=([^\s&]+)/, 1]

    # Signed-out click redirects to login first
    sign_out @user
    get review_network_request_url(token: raw_token, decision: "reject")
    assert_redirected_to new_user_session_path
    assert network.reload.pending?

    # Log in as company owner -> proceeds directly to confirmation page
    post user_session_url, params: {
      user: { email: partner_owner.email, password: "Password123!@#Secure" }
    }
    assert_redirected_to review_network_request_path(token: raw_token, decision: "reject")
    follow_redirect!
    assert_response :success
    assert_equal "same-origin", response.headers["Referrer-Policy"]

    assert_enqueued_emails 1 do
      post respond_network_request_url, params: { token: raw_token, decision: "reject" }
    end
    assert_redirected_to networks_path
    assert_includes flash[:notice], "Declined partner request"

    assert network.reload.rejected?
    assert_nil network.approval_token_digest
    refute_includes @user.reload.connected_companies, @other_company

    # Requester can later re-request the rejected company
    sign_in @user
    assert_emails 1 do
      post networks_url, params: { company_id: @other_company.id }
    end
    assert network.reload.pending?
  end

  test "in-app incoming request approve/reject enforces company ownership and blocks unauthorized users" do
    post networks_url, params: { company_id: @other_company.id }
    network = @user.networks.find_by!(company: @other_company)

    # Unauthorized third party cannot approve or reject
    stranger = User.create!(email: "stranger_#{Time.now.to_i}_#{rand(1000)}@example.com", password: "Password123!@#Secure")
    sign_in stranger
    patch approve_network_url(network)
    assert_redirected_to networks_path
    assert network.reload.pending?

    # Wrong signed-in user opening email review link is redirected with alert
    raw_token = network.generate_approval_token!
    get review_network_request_url(token: raw_token, decision: "approve")
    assert_redirected_to networks_path
    assert_includes flash[:alert], "different company account"

    # Target company owner sees incoming request on /networks and approves it in-app
    sign_in @other_company.user
    get networks_url
    assert_response :success
    assert_select "#incoming_partner_requests_section #incoming_network_request_#{network.id}", count: 1

    assert_enqueued_emails 1 do
      patch approve_network_url(network)
    end
    assert_redirected_to networks_path
    assert network.reload.approved?
  end

  test "expired approval token is rejected, resend rotates token with cooldown, and deliver_later is blocked" do
    ActionMailer::Base.deliveries.clear
    post networks_url, params: { company_id: @other_company.id }
    network = @user.networks.find_by!(company: @other_company)
    raw_token = network.generate_approval_token!

    # Resend within 60s cooldown is blocked
    assert_emails 0 do
      post resend_network_url(network)
    end
    assert_redirected_to networks_path
    assert_includes flash[:alert], "wait a minute"

    # After cooldown, resend rotates token and sends fresh email
    network.update_column(:approval_sent_at, 2.minutes.ago)
    assert_emails 1 do
      post resend_network_url(network)
    end
    assert_redirected_to networks_path
    assert_includes flash[:notice], "resent"

    # Old token is now invalidated; expired token is rejected
    fresh_token = network.generate_approval_token!
    network.update_column(:approval_expires_at, 1.hour.ago)
    sign_out @user
    get review_network_request_url(token: fresh_token, decision: "approve")
    assert_response :success
    assert_includes response.body, "unavailable"

    # Guarded delivery job blocks enqueueing raw approval token into ActiveJob/Redis
    assert_equal false, NetworkConnectionMailerDeliveryJob.log_arguments
    assert_raises(SecurityError) do
      NetworkConnectionMailer.partner_request(network, "secret-approval-token").deliver_later
    end
  end

  test "removing a connected company notifies the removed company owner in-app and via email" do
    remover_company = Company.create!(name: "Remover Holdings", user: @user)
    @user.update!(company: remover_company)
    @other_company.update!(email_address: "ops@acme.example")
    network = @user.networks.create!(company: @other_company, status: "approved")
    removed_owner = @other_company.user

    assert_difference -> { removed_owner.notifications.where(action: "network_partner_removed").count }, 1 do
      assert_enqueued_emails 1 do
        delete network_url(network)
      end
    end
    assert_redirected_to networks_path

    notif = removed_owner.notifications.where(action: "network_partner_removed").last
    assert_equal "system", notif.category
    assert_equal @user.id, notif.actor_id
    assert_equal @other_company, notif.notifiable
    assert_equal "/networks", notif.target_url
    assert_equal "Removed from Partner Network", notif.title
    assert_includes notif.message, "Remover Holdings"
    assert_includes notif.message, @other_company.name
    assert_equal "fa-solid fa-user-minus", notif.icon_config[:icon]

    # Canceling a pending partner request should NOT send a removed-from-network notification or email
    pending_network = @user.networks.create!(company: @other_company, status: "pending")
    assert_no_difference -> { removed_owner.notifications.where(action: "network_partner_removed").count } do
      assert_enqueued_emails 0 do
        delete network_url(pending_network)
      end
    end
    assert_redirected_to networks_path
    assert_includes flash[:notice], "canceled"
  end

  test "removing a network disconnects both connected users and undo restores both symmetrically" do
    my_company = Company.create!(name: "My Primary Corp", user: @user)
    @user.update!(company: my_company)
    partner_owner = @other_company.user

    user_network = @user.networks.create!(company: @other_company, status: "approved")
    partner_network = partner_owner.networks.create!(company: my_company, status: "approved")

    assert_includes @user.connected_companies, @other_company
    assert_includes partner_owner.connected_companies, my_company

    # Removing from @user's side disconnects BOTH users
    assert_difference -> { Network.count }, -2 do
      delete network_url(user_network)
    end
    assert_redirected_to networks_path
    undo_token = flash[:undo_token]
    assert undo_token.present?
    refute_includes @user.reload.connected_companies, @other_company
    refute_includes partner_owner.reload.connected_companies, my_company
    assert_not Network.exists?(partner_network.id)

    # Partner owner can no longer view my_company profile
    sign_in partner_owner
    get company_path(my_company)
    assert_redirected_to networks_path

    # Undo by @user restores BOTH sides symmetrically
    sign_in @user
    assert_difference -> { Network.count }, 2 do
      post undo_action_path, params: { token: undo_token }
    end
    assert_redirected_to networks_path
    assert_includes @user.reload.connected_companies, @other_company
    assert_includes partner_owner.reload.connected_companies, my_company
  end

  test "removing one company of a multi-company owner keeps reciprocal link until last connection is removed" do
    my_company = Company.create!(name: "My Multi Corp", user: @user)
    @user.update!(company: my_company)
    partner_owner = @other_company.user
    second_partner_company = Company.create!(name: "Acme Subsidiary", user: partner_owner)

    net_one = @user.networks.create!(company: @other_company, status: "approved")
    net_two = @user.networks.create!(company: second_partner_company, status: "approved")
    partner_owner.networks.create!(company: my_company, status: "approved")

    # Removing first company leaves second connection active, so partner_owner remains connected
    delete network_url(net_one)
    assert_includes partner_owner.reload.connected_companies, my_company

    # Removing last remaining company disconnects partner_owner as well
    delete network_url(net_two)
    refute_includes partner_owner.reload.connected_companies, my_company
  end
end
