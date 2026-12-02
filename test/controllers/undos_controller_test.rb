# frozen_string_literal: true

require "test_helper"

class UndosControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    suffix = "#{Time.now.to_i}_#{rand(100_000)}"
    @user = User.create!(
      email: "undo_user_#{suffix}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @other_user = User.create!(
      email: "undo_other_#{suffix}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @admin = User.create!(
      email: "undo_admin_#{suffix}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure",
      role: "superadmin"
    )

    @own_company = Company.create!(name: "Owner Co #{suffix}", user: @user)
    @user.update!(company: @own_company)

    @partner_company = Company.create!(name: "Partner Co #{suffix}", user: @other_user)
    @other_user.update!(company: @partner_company)

    @invoice = Invoice.create!(
      user: @user,
      sale_from: @own_company,
      recipient_company: @partner_company,
      invoice_type: "sale",
      invoice_category: "standard",
      invoice_number: "INV-UNDO-#{suffix}",
      status: "draft",
      archived: false,
      currency: "PHP",
      total: { "subtotal" => "1000.00", "grand_total" => "1000.00" }
    )
  end

  # --- Invoices ---

  test "undo restores archived and unarchived single invoice and renders undo button in flash" do
    sign_in @user

    patch archive_invoice_path(@invoice)
    assert_redirected_to invoices_path(tab: "sales-invoices")
    assert @invoice.reload.archived?
    token = flash[:undo_token]
    assert token.present?

    follow_redirect!
    assert_response :success
    assert_select "#flash_messages_container .custom_tfh_alert--undoable form[action='#{undo_action_path}']" do
      assert_select "input[name='token'][value='#{token}']"
      assert_select "button.tfh-undo-btn", text: /Undo/
    end
    # Ensure flash[:undo_token] does NOT render as an extra stray alert
    assert_select "#flash_messages_container .custom_tfh_alert", count: 1

    post undo_action_path, params: { token: token }
    assert_redirected_to invoices_path(tab: "sales-invoices")
    assert_not @invoice.reload.archived?
    assert_match(/restored from archive/i, flash[:notice])

    # Unarchive then undo back to archived
    @invoice.update!(archived: true)
    patch unarchive_invoice_path(@invoice)
    assert_not @invoice.reload.archived?
    unarchive_token = flash[:undo_token]
    assert unarchive_token.present?

    post undo_action_path, params: { token: unarchive_token }
    assert @invoice.reload.archived?
    assert_match(/re-archived/i, flash[:notice])
  end

  test "undo reverses bulk invoice archive, unarchive, and status changes" do
    sign_in @user
    inv2 = Invoice.create!(
      user: @user,
      sale_from: @own_company,
      recipient_company: @partner_company,
      invoice_type: "sale",
      invoice_category: "standard",
      invoice_number: "INV-UNDO-2-#{rand(100_000)}",
      status: "draft",
      archived: false
    )

    post bulk_action_invoices_path, params: {
      bulk_action: "archive",
      invoice_ids: [@invoice.id, inv2.id],
      tab: "sales-invoices"
    }
    assert @invoice.reload.archived?
    assert inv2.reload.archived?
    token = flash[:undo_token]
    assert token.present?

    post undo_action_path, params: { token: token }
    assert_not @invoice.reload.archived?
    assert_not inv2.reload.archived?

    # Bulk mark_sent then undo back to draft
    post bulk_action_invoices_path, params: {
      bulk_action: "mark_sent",
      invoice_ids: [@invoice.id, inv2.id],
      tab: "sales-invoices"
    }
    assert_equal "sent", @invoice.reload.status
    assert_equal "sent", inv2.reload.status
    status_token = flash[:undo_token]
    assert status_token.present?

    post undo_action_path, params: { token: status_token }
    assert_equal "draft", @invoice.reload.status
    assert_equal "draft", inv2.reload.status
  end

  # --- Networks ---

  test "undo reverses adding and removing a company from network" do
    sign_in @user

    # Add to network -> Undo removes it
    assert_difference -> { @user.networks.count }, 1 do
      post networks_path, params: { company_id: @partner_company.id }
    end
    add_token = flash[:undo_token]
    assert add_token.present?

    assert_difference -> { @user.networks.count }, -1 do
      post undo_action_path, params: { token: add_token }
    end
    assert_redirected_to networks_path

    # Remove from network -> Undo restores it
    network = @user.networks.create!(company: @partner_company)
    assert_difference -> { @user.networks.count }, -1 do
      delete network_path(network)
    end
    remove_token = flash[:undo_token]
    assert remove_token.present?

    assert_difference -> { @user.networks.count }, 1 do
      post undo_action_path, params: { token: remove_token }
    end
    assert_redirected_to networks_path
    assert @user.connected_companies.reload.include?(@partner_company)
  end

  # --- Notifications ---

  test "undo reverses notification mark read, mark unread, mark all read, bulk actions, and delete" do
    sign_in @user
    n1 = Notification.create!(
      recipient: @user,
      category: "invoices",
      action: "invoice_sent",
      title: "Invoice Sent",
      message: "Invoice sent to client",
      target_url: "/invoices/#{@invoice.id}"
    )
    n2 = Notification.create!(
      recipient: @user,
      category: "taxes",
      action: "tax_submitted",
      title: "Tax Filed",
      message: "Form 2307 filed",
      target_url: "/tax_submissions"
    )

    # Mark read via Turbo Stream includes Undo toast in turbo-stream response
    patch mark_as_read_notification_path(n1), as: :turbo_stream
    assert_response :success
    assert n1.reload.read?
    assert_select "turbo-stream[action='update'][target='flash_messages_container']" do
      assert_select "form[action='#{undo_action_path}'] input[name='token']"
    end
    read_token = response.body[/name="token"[^>]*value="([^"]+)"/, 1] || response.body[/value="([^"]+)"[^>]*name="token"/, 1]
    assert read_token.present?

    post undo_action_path, params: { token: read_token }
    assert n1.reload.unread?

    # Mark all as read -> Undo marks both unread
    post mark_all_as_read_notifications_path
    assert n1.reload.read?
    assert n2.reload.read?
    all_token = flash[:undo_token]
    assert all_token.present?

    post undo_action_path, params: { token: all_token }
    assert n1.reload.unread?
    assert n2.reload.unread?

    # Single delete -> Undo recreates notification
    assert_difference -> { @user.notifications.count }, -1 do
      delete notification_path(n1)
    end
    del_token = flash[:undo_token]
    assert del_token.present?

    assert_difference -> { @user.notifications.count }, 1 do
      post undo_action_path, params: { token: del_token }
    end
    restored = @user.notifications.find_by(title: "Invoice Sent")
    assert_not_nil restored
    assert_equal "invoices", restored.category
    assert_equal "/invoices/#{@invoice.id}", restored.read_attribute(:target_url)

    # Bulk destroy -> Undo restores all deleted notifications
    remaining_ids = @user.notifications.pluck(:id)
    assert_equal 2, remaining_ids.size
    assert_difference -> { @user.notifications.count }, -2 do
      post bulk_action_notifications_path, params: {
        bulk_action: "destroy",
        notification_ids: remaining_ids
      }
    end
    bulk_del_token = flash[:undo_token]
    assert bulk_del_token.present?

    assert_difference -> { @user.notifications.count }, 2 do
      post undo_action_path, params: { token: bulk_del_token }
    end
  end

  # --- Locations ---

  test "undo restores deleted location and re-links associated invoice foreign keys" do
    sign_in @user
    loc = @user.locations.create!(
      location_type: "Ship From",
      location_name: "Central Depot",
      country: "Philippines",
      company_name: @own_company.name,
      street: "123 Ayala Ave",
      city: "Makati"
    )
    @invoice.update!(ship_from_location_id: loc.id)

    assert_difference -> { @user.locations.count }, -1 do
      delete location_path(loc)
    end
    assert_nil @invoice.reload.ship_from_location_id
    token = flash[:undo_token]
    assert token.present?

    assert_difference -> { @user.locations.count }, 1 do
      post undo_action_path, params: { token: token }
    end
    assert_redirected_to locations_path

    restored_loc = @user.locations.find_by(location_name: "Central Depot")
    assert_not_nil restored_loc
    assert_equal "Makati", restored_loc.city
    assert_equal restored_loc.id, @invoice.reload.ship_from_location_id
  end

  test "undo restores bulk-deleted locations" do
    sign_in @user
    l1 = @user.locations.create!(location_type: "Ship From", location_name: "Site A", country: "PH", city: "Manila")
    l2 = @user.locations.create!(location_type: "Remit To", location_name: "Site B", country: "PH", city: "Cebu")

    assert_difference -> { @user.locations.count }, -2 do
      post bulk_action_locations_path, params: { bulk_action: "destroy", location_ids: [l1.id, l2.id] }
    end
    token = flash[:undo_token]
    assert token.present?

    assert_difference -> { @user.locations.count }, 2 do
      post undo_action_path, params: { token: token }
    end
    assert @user.locations.exists?(location_name: "Site A")
    assert @user.locations.exists?(location_name: "Site B")
  end

  # --- Tax Submissions & Admin Tax Submissions ---

  test "undo reverses tax submission status toggle and bulk archive" do
    sign_in @user
    submission = TaxSubmission.create!(
      email: @user.email,
      company: @own_company,
      invoice: @invoice,
      reviewed: false,
      processed: false,
      archived: false
    )

    patch tax_submission_path(submission), params: { tax_submission: { reviewed: true } }
    assert submission.reload.reviewed?
    token = flash[:undo_token]
    assert token.present?

    post undo_action_path, params: { token: token }
    assert_not submission.reload.reviewed?

    # Bulk archive -> Undo unarchives
    post bulk_action_tax_submissions_path, params: {
      bulk_action: "archive",
      tax_submission_ids: [submission.id]
    }
    assert submission.reload.archived?
    bulk_token = flash[:undo_token]
    assert bulk_token.present?

    post undo_action_path, params: { token: bulk_token }
    assert_not submission.reload.archived?
  end

  test "undo reverses admin tax submission update and enforces superadmin authorization" do
    submission = TaxSubmission.create!(
      email: @user.email,
      company: @own_company,
      invoice: @invoice,
      reviewed: false,
      processed: false,
      archived: false
    )

    sign_in @admin
    patch admin_tax_submission_path(submission), params: { tax_submission: { processed: true } }
    assert submission.reload.processed?
    admin_token = flash[:undo_token]
    assert admin_token.present?

    post undo_action_path, params: { token: admin_token }
    assert_not submission.reload.processed?

    # Even if a non-superadmin somehow obtained an admin action token signed for them, role check blocks it
    forged_for_user = UndoActionService.generate_token(
      user: @user,
      action: "admin_tax_submission_update",
      data: { id: submission.id, previous: { processed: true } },
      return_to: admin_tax_submissions_path
    )
    sign_out @admin
    sign_in @user
    post undo_action_path, params: { token: forged_for_user }
    assert_not submission.reload.processed?
    assert_match(/superadmin/i, flash[:alert])
  end

  # --- Payments ---

  test "undo restores a deleted payment receipt and recalculates invoice status" do
    @invoice.update!(status: "sent")
    payment = @invoice.payments.create!(
      user: @user,
      payment_method: "GCash",
      reference_number: "GC-UNDO-123",
      payment_date: Date.current,
      amount: 400.00,
      notes: "Partial payment"
    )
    @invoice.update!(status: "partially_paid")

    sign_in @user
    assert_difference -> { @invoice.payments.count }, -1 do
      delete invoice_payment_path(@invoice, payment)
    end
    assert_equal "sent", @invoice.reload.status
    token = flash[:undo_token]
    assert token.present?

    assert_difference -> { @invoice.payments.count }, 1 do
      post undo_action_path, params: { token: token }
    end
    assert_equal "partially_paid", @invoice.reload.status
    assert_equal 400.0, @invoice.total_paid
  end

  # --- Security Tests ---

  test "security: unauthenticated user cannot execute undo" do
    token = UndoActionService.generate_token(
      user: @user,
      action: "invoice_archive",
      data: { id: @invoice.id },
      return_to: invoices_path
    )

    @invoice.update!(archived: true)
    post undo_action_path, params: { token: token }
    assert_response :redirect
    assert @invoice.reload.archived?
  end

  test "security: cross-user token is rejected (tenant isolation)" do
    @invoice.update!(archived: true)
    token = UndoActionService.generate_token(
      user: @user,
      action: "invoice_archive",
      data: { id: @invoice.id },
      return_to: invoices_path
    )

    sign_in @other_user
    post undo_action_path, params: { token: token }
    assert @invoice.reload.archived?
    assert_match(/not authorized/i, flash[:alert])
  end

  test "security: single-use token replay is rejected" do
    sign_in @user
    patch archive_invoice_path(@invoice)
    token = flash[:undo_token]
    assert @invoice.reload.archived?

    # First undo succeeds
    post undo_action_path, params: { token: token }
    assert_not @invoice.reload.archived?

    # Re-archive and replay the exact same token -> blocked!
    @invoice.update!(archived: true)
    post undo_action_path, params: { token: token }
    assert @invoice.reload.archived?
    assert_match(/already been undone/i, flash[:alert])
  end

  test "security: tampered and expired tokens are rejected" do
    sign_in @user
    @invoice.update!(archived: true)

    # Tampered token
    post undo_action_path, params: { token: "tampered.invalid.token" }
    assert @invoice.reload.archived?
    assert_match(/expired or is no longer valid/i, flash[:alert])

    # Expired token
    token = UndoActionService.generate_token(
      user: @user,
      action: "invoice_archive",
      data: { id: @invoice.id },
      return_to: invoices_path
    )
    travel (UndoActionService::TOKEN_TTL + 1.minute) do
      post undo_action_path, params: { token: token }
      assert @invoice.reload.archived?
      assert_match(/expired or is no longer valid/i, flash[:alert])
    end
  end

  test "security: open redirect in return_to is neutralized" do
    assert_equal "/", UndoActionService.sanitize_return_path("https://evil.example/phish")
    assert_equal "/", UndoActionService.sanitize_return_path("//evil.example/phish")
    assert_equal "/", UndoActionService.sanitize_return_path("javascript:alert(1)")
    assert_equal "/invoices?tab=sales-invoices", UndoActionService.sanitize_return_path("/invoices?tab=sales-invoices")

    sign_in @user
    @invoice.update!(archived: true)
    token = UndoActionService.generate_token(
      user: @user,
      action: "invoice_archive",
      data: { id: @invoice.id },
      return_to: "https://evil.example/steal"
    )

    post undo_action_path, params: { token: token }
    assert_redirected_to root_path
  end
end
