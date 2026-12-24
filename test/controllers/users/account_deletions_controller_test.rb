# frozen_string_literal: true

require "test_helper"

class Users::AccountDeletionsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include ActionMailer::TestHelper

  setup do
    Rails.cache.clear
    @password = "Password123!@#Secure"
    @user = User.create!(
      email: "delete_me_#{Time.now.to_i}_#{rand(10000)}@example.com",
      password: @password,
      password_confirmation: @password,
      currency: "PHP"
    )
    @company = Company.create!(name: "Delete Test Corp", user: @user)
    @user.update!(company: @company)

    @other_user = User.create!(
      email: "other_keep_#{Time.now.to_i}_#{rand(10000)}@example.com",
      password: @password,
      password_confirmation: @password
    )
    @other_company = Company.create!(name: "Partner Keep Inc", user: @other_user)
    @other_user.update!(company: @other_company)
  end

  test "edit profile page renders Danger Zone section and deletion request modal" do
    sign_in @user
    get edit_profile_path
    assert_response :success
    assert_select "#account_deletion_section"
    assert_select "button#open_delete_account_modal_btn"
    assert_select "#deleteAccountModal form#request_account_deletion_form[action='#{profile_deletion_path}'][data-ajax-managed='true']"
    assert_select "input#delete_account_current_password[required]"
    assert_select "#delete_account_current_password_error[role='alert']"
    assert_select "#delete_account_form_error[role='alert']"
    assert_select "#delete_account_password_group .pe-password-toggle"
  end

  test "requesting deletion rejects wrong password without creating token or sending email" do
    sign_in @user

    assert_emails 0 do
      assert_enqueued_jobs 0 do
        post profile_deletion_path, params: { current_password: "WrongPassword123!" }
      end
    end

    assert_redirected_to edit_profile_path
    assert_includes flash[:alert], "Incorrect password"
    assert_nil @user.reload.account_deletion_token_digest
  end

  test "requesting deletion with valid password stores hashed token, sends verification email synchronously without enqueueing token in ActiveJob, and can be canceled" do
    sign_in @user

    assert_emails 1 do
      assert_enqueued_jobs 0 do
        post profile_deletion_path, params: { current_password: @password }
      end
    end

    assert_redirected_to edit_profile_path
    assert_includes flash[:notice], "30 minutes"

    @user.reload
    assert_not_nil @user.account_deletion_token_digest
    assert_not_nil @user.account_deletion_sent_at
    assert @user.account_deletion_pending?

    # Edit profile page now displays pending verification banner + cancel button
    get edit_profile_path
    assert_response :success
    assert_select "#account_deletion_pending_banner"
    assert_select "#cancel_account_deletion_btn"

    # Canceling revokes token immediately
    delete profile_deletion_path
    assert_redirected_to edit_profile_path
    assert_includes flash[:notice], "canceled"
    assert_nil @user.reload.account_deletion_token_digest
    assert_not @user.account_deletion_pending?
  end

  test "verification email uses trusted dev host/port without enqueueing raw token in ActiveJob" do
    sign_in @user
    ActionMailer::Base.deliveries.clear

    assert_emails 1 do
      assert_enqueued_jobs 0 do
        post "http://172.22.1.154:9007#{profile_deletion_path}", params: { current_password: @password }
      end
    end

    assert_redirected_to "http://172.22.1.154:9007#{edit_profile_path}"
    sent_mail = ActionMailer::Base.deliveries.last
    assert_not_nil sent_mail
    html = sent_mail.html_part.decoded
    text = sent_mail.text_part.decoded

    assert_match %r{http://172\.22\.1\.154:9007/profile/deletion/confirm\?token=[^"&<\s]+}, html
    assert_match %r{http://172\.22\.1\.154:9007/profile/deletion/confirm\?token=\S+}, text
    refute_includes html, "http://localhost:9007"

    # Extract exact URL from email and verify clicking it opens the confirmation page
    extracted_url = html[%r{http://172\.22\.1\.154:9007/profile/deletion/confirm\?token=[^"&<\s]+}]
    assert extracted_url.present?
    get extracted_url
    assert_response :success
    assert_select "form#confirm_account_deletion_form"
  end

  test "blocks Host Header Poisoning and X-Forwarded-Host spoofing in deletion verification emails" do
    sign_in @user
    ActionMailer::Base.deliveries.clear

    assert_emails 1 do
      assert_enqueued_jobs 0 do
        post profile_deletion_path,
             params: { current_password: @password },
             headers: {
               "HOST" => "evil-phisher.attacker.test",
               "HTTP_X_FORWARDED_HOST" => "evil-phisher.attacker.test"
             }
      end
    end

    sent_mail = ActionMailer::Base.deliveries.last
    assert_not_nil sent_mail
    html = sent_mail.html_part.decoded
    text = sent_mail.text_part.decoded

    refute_includes html, "evil-phisher.attacker.test"
    refute_includes text, "evil-phisher.attacker.test"
    assert_includes html, "http://www.example.com/profile/deletion/confirm?token="
    assert_includes text, "http://www.example.com/profile/deletion/confirm?token="
  end

  test "enforces canonical APP_HOST over request host when configured" do
    sign_in @user
    ActionMailer::Base.deliveries.clear

    original_app_host = ENV["APP_HOST"]
    original_app_protocol = ENV["APP_PROTOCOL"]
    begin
      ENV["APP_HOST"] = "taxformhub.company.example"
      ENV["APP_PROTOCOL"] = "https"

      assert_emails 1 do
        post "http://172.22.1.154:9007#{profile_deletion_path}", params: { current_password: @password }
      end

      sent_mail = ActionMailer::Base.deliveries.last
      html = sent_mail.html_part.decoded
      assert_includes html, "https://taxformhub.company.example/profile/deletion/confirm?token="
      refute_includes html, "172.22.1.154"
    ensure
      ENV["APP_HOST"] = original_app_host
      ENV["APP_PROTOCOL"] = original_app_protocol
    end
  end

  test "AccountMailer blocks enqueueing deletion_verification into ActiveJob/Redis and disables argument logging" do
    assert_equal false, AccountMailerDeliveryJob.log_arguments

    assert_raises(SecurityError) do
      AccountMailer.deletion_verification(@user, "never-log-this-secret-token").deliver_later
    end
  end

  test "direct Devise DELETE /users cannot bypass email verification" do
    sign_in @user

    assert_no_difference("User.count") do
      delete user_registration_path
    end

    assert_redirected_to edit_profile_path
    assert_includes flash[:alert], "email verification"
  end

  test "GET confirm page validates token without deleting and works both signed in and signed out" do
    raw_token = @user.generate_account_deletion_token!

    # Signed out (e.g., opened email on another device) renders clean standalone page without logged-in sidebar
    assert_no_difference("User.count") do
      get confirm_profile_deletion_path(token: raw_token)
    end
    assert_response :success
    assert_select ".app-sidebar", count: 0
    assert_select "form#confirm_account_deletion_form"
    assert_select "input#confirmation_text[required]"
    assert_includes response.body, @user.email

    # Signed in as the same user
    sign_in @user
    assert_no_difference("User.count") do
      get confirm_profile_deletion_path(token: raw_token)
    end
    assert_response :success
  end

  test "expired deletion link is rejected on both GET and DELETE" do
    raw_token = @user.generate_account_deletion_token!
    @user.update_column(:account_deletion_sent_at, 31.minutes.ago)

    get confirm_profile_deletion_path(token: raw_token)
    assert_redirected_to new_user_session_path
    assert_includes flash[:alert], "expired or is invalid"

    assert_no_difference("User.count") do
      delete confirm_profile_deletion_path, params: { token: raw_token, confirmation_text: "DELETE" }
    end
    assert_redirected_to new_user_session_path
    assert_includes flash[:alert], "expired or is invalid"
  end

  test "another signed-in user cannot use a different user's deletion token" do
    raw_token = @user.generate_account_deletion_token!
    sign_in @other_user

    get confirm_profile_deletion_path(token: raw_token)
    assert_redirected_to edit_profile_path
    assert_includes flash[:alert], "different account"

    assert_no_difference("User.count") do
      delete confirm_profile_deletion_path, params: { token: raw_token, confirmation_text: "DELETE" }
    end
    assert_redirected_to edit_profile_path
    assert User.exists?(@user.id)
  end

  test "confirming deletion requires typing DELETE and cleanly removes user plus all dependent records" do
    # Create rich dependent graph across all FK tables
    invoice = Invoice.create!(
      user: @user,
      sale_from: @company,
      recipient_company: @other_company,
      invoice_type: "sale",
      invoice_category: "standard",
      invoice_number: "INV-DEL-#{rand(1000..9999)}",
      currency: "PHP",
      line_items_data: [{ "description" => "Service", "quantity" => "1", "price" => "1000.00", "tax" => "0" }]
    )
    TaxSubmission.create!(email: @user.email, company: @company, invoice: invoice, details: "Form 2307")
    @user.networks.create!(company: @other_company)
    @other_user.networks.create!(company: @company)
    Location.create!(user: @user, location_name: "HQ Office", location_type: "ship_from")
    Notification.create!(recipient: @user, actor: @other_user, category: "invoices", action: "invoice_sent", title: "Own notif")
    cross_notif = Notification.create!(recipient: @other_user, actor: @user, category: "invoices", action: "invoice_sent", title: "Cross notif")

    sign_in @user
    raw_token = @user.generate_account_deletion_token!

    # Wrong confirmation word does not delete
    assert_no_difference("User.count") do
      delete confirm_profile_deletion_path, params: { token: raw_token, confirmation_text: "NOPE" }
    end
    assert_response :unprocessable_entity
    assert_includes flash[:alert], "type DELETE"

    # Correct confirmation permanently deletes account, cleans up FKs, sends final email, and invalidates token
    assert_enqueued_emails 1 do
      assert_difference("User.count", -1) do
        delete confirm_profile_deletion_path, params: { token: raw_token, confirmation_text: "DELETE" }
      end
    end

    assert_redirected_to new_user_session_path
    assert_includes flash[:notice], "permanently deleted"
    assert_not User.exists?(@user.id)
    assert_not Company.exists?(@company.id)
    assert_not Invoice.exists?(invoice.id)

    # Other user's notification remains intact with actor_id nullified
    assert Notification.exists?(cross_notif.id)
    assert_nil cross_notif.reload.actor_id

    # Replaying the token after deletion fails cleanly
    get confirm_profile_deletion_path(token: raw_token)
    assert_redirected_to new_user_session_path
    assert_includes flash[:alert], "expired or is invalid"
  end

  test "deleting account preserves and anonymizes counterparty invoices, payments, subscriptions, and tax submissions" do
    @company.update!(
      email_address: "billing@deletetestcorp.example",
      phone: "09171234567",
      address: "123 Private St, Makati",
      tax_id_number: "123-456-789-000"
    )

    # Counterparty (@other_user) settled invoice referencing @user's @company
    counterparty_invoice = Invoice.create!(
      user: @other_user,
      sale_from: @other_company,
      recipient_company: @company,
      invoice_type: "sale",
      invoice_category: "standard",
      status: "paid",
      invoice_number: "CP-INV-#{rand(1000..9999)}",
      currency: "PHP",
      total: { "grand_total" => "2500.00", "subtotal" => "2500.00" },
      line_items_data: [{ "description" => "Retainer", "quantity" => "1", "price" => "2500.00", "tax" => "0" }]
    )
    counterparty_payment = Payment.create!(
      invoice: counterparty_invoice,
      user: @other_user,
      amount: 2500.00,
      payment_method: "Bank Transfer",
      reference_number: "REF-CP-001",
      payment_date: Date.current
    )
    counterparty_subscription = Subscription.create!(
      user: @other_user,
      sale_from_company: @other_company,
      recipient_company: @company,
      status: "cancelled",
      billing_cycle: "monthly",
      start_date: 2.months.ago.to_date,
      end_date: 1.month.ago.to_date,
      current_period_start: 2.months.ago.to_date,
      current_period_end: 1.month.ago.to_date,
      next_invoice_date: Date.current + 1.month,
      quantity: 1,
      unit_price: 2500.00,
      currency: "PHP",
      description: "Ended Contract"
    )
    counterparty_tax_submission = TaxSubmission.create!(
      email: @other_user.email,
      company: @company,
      company_name: @company.name,
      invoice: counterparty_invoice,
      details: "Processed 2307 for counterparty",
      reviewed: true,
      processed: true
    )

    # Own settled purchase invoice backing an incoming processed tax submission filed TO @other_company
    own_shared_invoice = Invoice.create!(
      user: @user,
      sale_from: @other_company,
      recipient_company: @company,
      invoice_type: "purchase",
      invoice_category: "standard",
      status: "paid",
      invoice_number: "OWN-SHARED-#{rand(1000..9999)}",
      currency: "PHP",
      recipient_note: "Private buyer note",
      total: { "grand_total" => "1000.00", "subtotal" => "1000.00" },
      line_items_data: [{ "description" => "Audit", "quantity" => "1", "price" => "1000.00", "tax" => "0" }]
    )
    own_shared_payment = Payment.create!(
      invoice: own_shared_invoice,
      user: @user,
      amount: 1000.00,
      payment_method: "Bank Transfer",
      reference_number: "REF-OWN-001",
      payment_date: Date.current
    )
    incoming_partner_tax_submission = TaxSubmission.create!(
      email: @user.email,
      company: @other_company,
      company_name: @other_company.name,
      invoice: own_shared_invoice,
      details: "Buyer 2307 filed to Partner Keep Inc",
      reviewed: true,
      processed: true
    )

    # Purely private draft invoice (should still be hard-deleted)
    private_draft = Invoice.create!(
      user: @user,
      sale_from: @company,
      recipient_company: @other_company,
      invoice_type: "sale",
      invoice_category: "standard",
      status: "draft",
      invoice_number: "DRAFT-PRIV-#{rand(1000..9999)}",
      currency: "PHP",
      line_items_data: [{ "description" => "Draft item", "quantity" => "1", "price" => "500.00", "tax" => "0" }]
    )

    @other_user.networks.create!(company: @company)

    sign_in @user

    # Edit profile warns about shared records but allows deletion (all settled/processed)
    get edit_profile_path
    assert_response :success
    assert_select "#account_deletion_shared_records_notice"
    assert_select "#account_deletion_obligations_blocker", count: 0
    assert_select "button#open_delete_account_modal_btn:not([disabled])"

    raw_token = @user.generate_account_deletion_token!
    get confirm_profile_deletion_path(token: raw_token)
    assert_response :success
    assert_select "#account_deletion_shared_notice"
    assert_select "form#confirm_account_deletion_form"

    assert_difference("User.count", -1) do
      delete confirm_profile_deletion_path, params: { token: raw_token, confirmation_text: "DELETE" }
    end
    assert_redirected_to new_user_session_path

    # User and purely private draft are gone
    assert_not User.exists?(@user.id)
    assert_not Invoice.exists?(private_draft.id)

    # All counterparty financial & tax records survive 100% intact
    assert Invoice.exists?(counterparty_invoice.id)
    assert Payment.exists?(counterparty_payment.id)
    assert Subscription.exists?(counterparty_subscription.id)
    assert TaxSubmission.exists?(counterparty_tax_submission.id)

    # Counterparty incoming tax submission & its backing invoice/payment survive with original details intact
    assert TaxSubmission.exists?(incoming_partner_tax_submission.id)
    assert_equal @user.email, incoming_partner_tax_submission.reload.email
    assert Invoice.exists?(own_shared_invoice.id)
    assert_nil own_shared_invoice.reload.user_id
    assert_equal "Private buyer note", own_shared_invoice.recipient_note
    assert Payment.exists?(own_shared_payment.id)
    assert_nil own_shared_payment.reload.user_id

    # Referenced company is soft-deleted (inaccessible as a live profile, disconnected from networks)
    # while preserving its original legal/business details on surviving invoices & tax filings
    assert Company.exists?(@company.id)
    deactivated = @company.reload
    assert deactivated.tombstoned?
    assert_not deactivated.anonymized?
    assert_not_nil deactivated.deleted_at
    assert_nil deactivated.user_id
    assert_equal @company.name, deactivated.name
    assert_equal "billing@deletetestcorp.example", deactivated.email_address
    assert_equal "09171234567", deactivated.phone
    assert_equal "123 Private St, Makati", deactivated.address
    assert_equal "123-456-789-000", deactivated.tax_id_number
    assert_equal deactivated.name, counterparty_tax_submission.reload.company_name
    assert_equal 0, Network.where(company_id: @company.id).count

    # Counterparty can still view their invoice and tax submissions with the real company name,
    # while navigating to the deleted company profile shows "This company no longer exists on Tax Form Hub"
    sign_in @other_user
    get invoice_path(counterparty_invoice)
    assert_response :success
    assert_includes response.body, deactivated.name

    get tax_submissions_home_path
    assert_response :success

    # Direct view / edit redirect / recommendation on deleted company are inaccessible and show unavailable page
    get company_path(deactivated)
    assert_response :gone
    assert_select "#company_unavailable_card"
    assert_includes response.body, "This company no longer exists on Tax Form Hub"
    refute_includes response.body, "billing@deletetestcorp.example"
    refute_includes response.body, "123-456-789-000"

    get companies_path(id: deactivated.slug)
    assert_redirected_to company_path(deactivated)
    follow_redirect!
    assert_response :gone
    assert_select "#company_unavailable_card"

    get edit_company_path(deactivated)
    assert_redirected_to company_path(deactivated)

    assert_no_difference("Recommendation.count") do
      post company_recommendations_path(deactivated), params: { recommendation: { text: "Should not post" } }
    end
    assert_redirected_to company_path(deactivated)

    # Deleted company is hidden from Networks search and cannot be re-connected
    get networks_path(query: deactivated.name)
    assert_response :success
    refute_includes response.body, "company_id=#{@company.id}"

    post networks_path, params: { company_id: @company.id }
    assert_redirected_to networks_path
    assert_includes flash[:alert], "no longer active"
  end

  test "blocks deletion request and confirmation when unsettled invoices exist" do
    Invoice.create!(
      user: @user,
      sale_from: @company,
      recipient_company: @other_company,
      invoice_type: "sale",
      invoice_category: "standard",
      status: "sent",
      invoice_number: "OPEN-INV-#{rand(1000..9999)}",
      currency: "PHP",
      line_items_data: [{ "description" => "Open work", "quantity" => "1", "price" => "1500.00", "tax" => "0" }]
    )

    sign_in @user

    # Danger zone disables button and renders active obligations checklist
    get edit_profile_path
    assert_response :success
    assert_select "#account_deletion_obligations_blocker"
    assert_select "button#open_delete_account_modal_btn[disabled]"

    # Server blocks POST /profile/deletion
    assert_emails 0 do
      post profile_deletion_path, params: { current_password: @password }
    end
    assert_redirected_to edit_profile_path
    assert_includes flash[:alert], "unsettled invoice"
    assert_nil @user.reload.account_deletion_token_digest

    # Even if a token was generated before the invoice became active, GET & DELETE confirm block deletion
    raw_token = @user.generate_account_deletion_token!
    get confirm_profile_deletion_path(token: raw_token)
    assert_response :success
    assert_select "#account_deletion_confirm_blocker"
    assert_select "form#confirm_account_deletion_form", count: 0

    assert_no_difference("User.count") do
      delete confirm_profile_deletion_path, params: { token: raw_token, confirmation_text: "DELETE" }
    end
    assert_response :unprocessable_entity
    assert_includes flash[:alert], "unsettled invoice"
    assert User.exists?(@user.id)
  end

  test "blocks deletion when active counterparty subscription or pending tax submission exists" do
    # Active counterparty subscription referencing @user's company
    active_sub = Subscription.create!(
      user: @other_user,
      sale_from_company: @other_company,
      recipient_company: @company,
      status: "active",
      billing_cycle: "monthly",
      start_date: 1.week.ago.to_date,
      current_period_start: 1.week.ago.to_date,
      current_period_end: 3.weeks.from_now.to_date,
      next_invoice_date: 3.weeks.from_now.to_date,
      quantity: 1,
      unit_price: 500.00,
      currency: "PHP",
      description: "Active Monthly Plan"
    )

    sign_in @user
    assert_emails 0 do
      post profile_deletion_path, params: { current_password: @password }
    end
    assert_redirected_to edit_profile_path
    assert_includes flash[:alert], "active subscription"

    # Cancel subscription, then add an unprocessed counterparty tax submission
    active_sub.update!(status: "cancelled", end_date: Date.current)

    paid_inv = Invoice.create!(
      user: @other_user,
      sale_from: @other_company,
      recipient_company: @company,
      invoice_type: "sale",
      invoice_category: "standard",
      status: "paid",
      invoice_number: "PAID-PEND-TS-#{rand(1000..9999)}",
      currency: "PHP",
      line_items_data: [{ "description" => "Item", "quantity" => "1", "price" => "500.00", "tax" => "0" }]
    )
    TaxSubmission.create!(
      email: @other_user.email,
      company: @company,
      invoice: paid_inv,
      details: "Pending Form 2307",
      processed: false
    )

    assert_emails 0 do
      post profile_deletion_path, params: { current_password: @password }
    end
    assert_redirected_to edit_profile_path
    assert_includes flash[:alert], "pending tax submission"
  end

  test "blocks sole superadmin from deleting self but allows deletion when another superadmin exists" do
    # Ensure @user is the sole superadmin in the database
    User.where(role: "superadmin").where.not(id: @user.id).update_all(role: "user")
    @user.update!(role: "superadmin")
    assert @user.sole_superadmin?

    sign_in @user

    # Danger zone disables Delete button and displays sole superadmin blocker
    get edit_profile_path
    assert_response :success
    assert_select "#account_deletion_obligations_blocker"
    assert_includes response.body, "Sole superadmin account"
    assert_select "button#open_delete_account_modal_btn[disabled]"

    # Server blocks POST /profile/deletion
    assert_emails 0 do
      post profile_deletion_path, params: { current_password: @password }
    end
    assert_redirected_to edit_profile_path
    assert_includes flash[:alert], "sole superadmin"
    assert_nil @user.reload.account_deletion_token_digest

    # Even with a pre-existing token (e.g. second superadmin demoted later), GET & DELETE confirm block deletion
    raw_token = @user.generate_account_deletion_token!
    get confirm_profile_deletion_path(token: raw_token)
    assert_response :success
    assert_select "#account_deletion_confirm_blocker"
    assert_select "form#confirm_account_deletion_form", count: 0

    assert_no_difference("User.count") do
      delete confirm_profile_deletion_path, params: { token: raw_token, confirmation_text: "DELETE" }
    end
    assert_response :unprocessable_entity
    assert_includes flash[:alert], "sole superadmin"
    assert User.exists?(@user.id)

    # Service-level call also refuses to delete the sole superadmin
    assert_raises(Users::AccountDeletionService::ActiveObligationsError) do
      @user.permanently_delete_account!
    end

    # Promoting a second superadmin unblocks deletion of the first, then locks the remaining superadmin
    @other_user.update!(role: "superadmin")
    assert_not @user.sole_superadmin?

    assert_difference("User.count", -1) do
      delete confirm_profile_deletion_path, params: { token: raw_token, confirmation_text: "DELETE" }
    end
    assert_redirected_to new_user_session_path
    assert_not User.exists?(@user.id)
    assert @other_user.reload.sole_superadmin?
  end

  test "changing email or password immediately revokes any pending deletion verification link" do
    sign_in @user

    # Request deletion and confirm link is initially active
    assert_emails 1 do
      post profile_deletion_path, params: { current_password: @password }
    end
    sent_mail = ActionMailer::Base.deliveries.last
    extracted_token = sent_mail.text_part.decoded[/token=([^\s]+)/, 1]
    assert extracted_token.present?
    assert @user.reload.account_deletion_pending?

    # Changing only currency keeps the pending deletion link active
    put profile_path, params: { user: { email: @user.email, currency: "USD" } }
    assert_redirected_to edit_profile_path
    assert @user.reload.account_deletion_pending?

    # Changing email revokes the pending deletion link atomically
    new_email = "changed_#{Time.now.to_i}_#{rand(10000)}@example.com"
    put profile_path, params: { user: { email: new_email, currency: "USD" } }
    assert_redirected_to edit_profile_path
    assert_includes flash[:notice], "pending account deletion link was canceled"

    @user.reload
    assert_equal new_email, @user.email
    assert_nil @user.account_deletion_token_digest
    assert_nil @user.account_deletion_sent_at
    assert_not @user.account_deletion_pending?

    # Old email's deletion link is now rejected on both GET and DELETE
    get confirm_profile_deletion_path(token: extracted_token)
    assert_redirected_to edit_profile_path
    assert_includes flash[:alert], "expired or is invalid"

    assert_no_difference("User.count") do
      delete confirm_profile_deletion_path, params: { token: extracted_token, confirmation_text: "DELETE" }
    end
    assert_redirected_to edit_profile_path
    assert User.exists?(@user.id)

    # Changing password also revokes a newly generated pending deletion token
    second_token = @user.generate_account_deletion_token!
    assert @user.reload.account_deletion_pending?

    new_password = "NewPassword456!@#Secure"
    put profile_path, params: {
      user: {
        email: @user.email,
        currency: @user.currency,
        current_password: @password,
        password: new_password,
        password_confirmation: new_password
      }
    }
    assert_redirected_to edit_profile_path
    assert_includes flash[:notice], "pending account deletion link was canceled"
    assert_nil @user.reload.account_deletion_token_digest
    assert_nil User.find_by_valid_account_deletion_token(second_token)
  end

  test "JSON deletion request returns inline 422 errors for blank/wrong password and 200 JSON on success" do
    sign_in @user

    # Blank password -> 422 JSON targeting current_password field (modal stays open)
    assert_emails 0 do
      post profile_deletion_path, params: { current_password: "" }, as: :json
    end
    assert_response :unprocessable_entity
    blank_json = JSON.parse(response.body)
    assert_equal false, blank_json["ok"]
    assert_equal "current_password", blank_json["field"]
    assert_includes blank_json["error"], "enter your current password"

    # Wrong password -> 422 JSON targeting current_password field (no redirect, no token)
    assert_emails 0 do
      post profile_deletion_path, params: { current_password: "WrongPassword123!" }, as: :json
    end
    assert_response :unprocessable_entity
    wrong_json = JSON.parse(response.body)
    assert_equal false, wrong_json["ok"]
    assert_equal "current_password", wrong_json["field"]
    assert_includes wrong_json["error"], "Incorrect password"
    assert_nil @user.reload.account_deletion_token_digest

    # Blocking obligation -> 422 JSON targeting modal-level base alert
    open_inv = Invoice.create!(
      user: @user,
      sale_from: @company,
      recipient_company: @other_company,
      invoice_type: "sale",
      invoice_category: "standard",
      status: "sent",
      invoice_number: "JSON-OPEN-#{rand(1000..9999)}",
      currency: "PHP",
      line_items_data: [{ "description" => "Open", "quantity" => "1", "price" => "100.00", "tax" => "0" }]
    )
    assert_emails 0 do
      post profile_deletion_path, params: { current_password: @password }, as: :json
    end
    assert_response :unprocessable_entity
    blocked_json = JSON.parse(response.body)
    assert_equal false, blocked_json["ok"]
    assert_equal "base", blocked_json["field"]
    assert_includes blocked_json["error"], "unsettled invoice"

    # Settle invoice -> valid password succeeds with 200 JSON + redirect_url + flash notice
    open_inv.update!(status: "paid")
    assert_emails 1 do
      assert_enqueued_jobs 0 do
        post profile_deletion_path, params: { current_password: @password }, as: :json
      end
    end
    assert_response :ok
    ok_json = JSON.parse(response.body)
    assert_equal true, ok_json["ok"]
    assert_equal edit_profile_path, ok_json["redirect_url"]
    assert_includes ok_json["notice"], "30 minutes"
    assert_includes flash[:notice], "30 minutes"
    assert @user.reload.account_deletion_pending?
  end

  test "does not show unsettled invoice warning when user archived or has no own open invoices even if counterparty copy is unarchived" do
    inv_num = "ARCH-MIRROR-#{rand(1000..9999)}"

    # User's own sale invoice is archived (user has 0 open invoices on /invoices)
    own_sale = Invoice.create!(
      user: @user,
      sale_from: nil,
      recipient_company: @other_company,
      invoice_type: "sale",
      invoice_category: "standard",
      status: "sent",
      archived: true,
      invoice_number: inv_num,
      currency: "PHP",
      total: { "grand_total" => "124.23", "subtotal" => "124.23" },
      line_items_data: [{ "description" => "Service", "quantity" => "1", "price" => "124.23", "tax" => "0" }]
    )

    # Counterparty's mirrored purchase invoice is still unarchived and pending
    counterparty_purchase = Invoice.create!(
      user: @other_user,
      sale_from: @company,
      recipient_company: @other_company,
      invoice_type: "purchase",
      invoice_category: "standard",
      status: "pending",
      archived: false,
      invoice_number: inv_num,
      currency: "PHP",
      total: { "grand_total" => "124.23", "subtotal" => "124.23" },
      line_items_data: [{ "description" => "Service", "quantity" => "1", "price" => "124.23", "tax" => "0" }]
    )

    sign_in @user
    obligations = @user.account_deletion_obligations
    assert_equal 0, obligations.unsettled_invoices_count
    assert_not obligations.blocking?
    assert_equal 1, obligations.counterparty_invoices_count

    get edit_profile_path
    assert_response :success
    assert_select "#account_deletion_obligations_blocker", count: 0
    assert_select "#account_deletion_shared_records_notice", count: 1
    assert_select "button#open_delete_account_modal_btn:not([disabled])"

    # Counterparty (@other_user) who STILL has unarchived open purchase invoice IS blocked
    sign_out @user
    sign_in @other_user
    assert_equal 1, @other_user.account_deletion_obligations.unsettled_invoices_count
    assert @other_user.account_deletion_obligations.blocking?

    # Once @other_user archives their purchase copy, their warning clears too
    counterparty_purchase.update!(archived: true)
    assert_equal 0, @other_user.account_deletion_obligations.unsettled_invoices_count
    assert_not @other_user.account_deletion_obligations.blocking?
    sign_out @other_user

    # Deleting @user still preserves & anonymizes counterparty_purchase
    sign_in @user
    raw_token = @user.generate_account_deletion_token!
    assert_difference("User.count", -1) do
      delete confirm_profile_deletion_path, params: { token: raw_token, confirmation_text: "DELETE" }
    end
    assert_not Invoice.exists?(own_sale.id)
    assert Invoice.exists?(counterparty_purchase.id)
    assert @company.reload.tombstoned?
  end

  test "does not show unsettled invoice warning for credit notes, credit-noted invoices, quotes, drafts, or fully paid invoices" do
    # 1. Standard invoice offset by a credit note (cannot be marked paid or archived)
    credited_inv = Invoice.create!(
      user: @user,
      sale_from: @company,
      recipient_company: @other_company,
      invoice_type: "sale",
      invoice_category: "standard",
      status: "sent",
      archived: false,
      invoice_number: "CN-OFFSET-#{rand(1000..9999)}",
      currency: "PHP",
      total: { "grand_total" => "1000.00", "subtotal" => "1000.00" },
      line_items_data: [{ "description" => "Reversed item", "quantity" => "1", "price" => "1000.00", "tax" => "0" }]
    )
    Invoice.create!(
      user: @user,
      sale_from: @company,
      recipient_company: @other_company,
      invoice_type: "sale",
      invoice_category: "credit_note",
      credit_note_original_invoice_id: credited_inv.id,
      status: "sent",
      archived: false,
      invoice_number: "CN-#{credited_inv.invoice_number}",
      currency: "PHP",
      total: { "grand_total" => "1000.00", "subtotal" => "1000.00" },
      line_items_data: [{ "description" => "Credit reversal", "quantity" => "1", "price" => "1000.00", "tax" => "0" }]
    )

    # 2. Open quote and draft standard invoice
    Invoice.create!(
      user: @user,
      sale_from: @company,
      recipient_company: @other_company,
      invoice_type: "sale",
      invoice_category: "quote",
      status: "sent",
      archived: false,
      invoice_number: "Q-OPEN-#{rand(1000..9999)}",
      currency: "PHP",
      line_items_data: [{ "description" => "Quote item", "quantity" => "1", "price" => "500.00", "tax" => "0" }]
    )
    Invoice.create!(
      user: @user,
      sale_from: @company,
      recipient_company: @other_company,
      invoice_type: "sale",
      invoice_category: "standard",
      status: "draft",
      archived: false,
      invoice_number: "DRAFT-OPEN-#{rand(1000..9999)}",
      currency: "PHP",
      line_items_data: [{ "description" => "Draft item", "quantity" => "1", "price" => "500.00", "tax" => "0" }]
    )

    # 3. Standard invoice with full payments recorded even if status stayed partially_paid
    fully_covered_inv = Invoice.create!(
      user: @user,
      sale_from: @company,
      recipient_company: @other_company,
      invoice_type: "sale",
      invoice_category: "standard",
      status: "partially_paid",
      archived: false,
      invoice_number: "COVERED-#{rand(1000..9999)}",
      currency: "PHP",
      total: { "grand_total" => "750.00", "subtotal" => "750.00" },
      line_items_data: [{ "description" => "Settled by payments", "quantity" => "1", "price" => "750.00", "tax" => "0" }]
    )
    Payment.create!(
      invoice: fully_covered_inv,
      user: @user,
      amount: 750.00,
      payment_method: "Bank Transfer",
      reference_number: "REF-FULL-750",
      payment_date: Date.current
    )

    obligations = @user.account_deletion_obligations
    assert_equal 0, obligations.unsettled_invoices_count
    assert_not obligations.blocking?
  end
end
