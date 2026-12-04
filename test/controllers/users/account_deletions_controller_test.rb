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
    assert_select "#deleteAccountModal form#request_account_deletion_form[action='#{profile_deletion_path}']"
    assert_select "input#delete_account_current_password[required]"
  end

  test "requesting deletion rejects wrong password without creating token or sending email" do
    sign_in @user

    assert_enqueued_emails 0 do
      post profile_deletion_path, params: { current_password: "WrongPassword123!" }
    end

    assert_redirected_to edit_profile_path
    assert_includes flash[:alert], "Incorrect password"
    assert_nil @user.reload.account_deletion_token_digest
  end

  test "requesting deletion with valid password stores hashed token, sends verification email with 30-minute expiry, and can be canceled" do
    sign_in @user

    assert_enqueued_emails 1 do
      post profile_deletion_path, params: { current_password: @password }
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

  test "verification email uses the actual request host and port so Gmail link loads confirmation page" do
    sign_in @user
    ActionMailer::Base.deliveries.clear

    perform_enqueued_jobs do
      post "http://172.22.1.154:9007#{profile_deletion_path}", params: { current_password: @password }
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
end
