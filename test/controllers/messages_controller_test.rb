# frozen_string_literal: true

require "test_helper"

class MessagesControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @alice = User.create!(
      name: "Alice Reyes",
      email: "alice_inbox_#{SecureRandom.hex(4)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @alice_company = Company.create!(
      name: "Apex Billing Studio",
      country: "Philippines",
      user: @alice
    )
    @alice.update_column(:company_id, @alice_company.id)

    @bob = User.create!(
      name: "Bob Santos",
      email: "bob_inbox_#{SecureRandom.hex(4)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @bob_company = Company.create!(
      name: "Northwind Retail Corp",
      country: "Philippines",
      user: @bob
    )
    @bob.update_column(:company_id, @bob_company.id)

    @carol = User.create!(
      name: "Carol Lim",
      email: "carol_inbox_#{SecureRandom.hex(4)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @carol_company = Company.create!(
      name: "Harbor Logistics Co",
      country: "Philippines",
      user: @carol
    )
    @carol.update_column(:company_id, @carol_company.id)

    # Invoice 1: Alice (sale) <-> Bob (purchase)
    @sale_inv_1 = Invoice.create!(
      user: @alice,
      recipient_company: @bob_company,
      invoice_number: "2026-00001-101",
      invoice_type: "sale",
      invoice_category: "standard",
      status: "sent",
      currency: "PHP",
      issue_date: Date.current,
      line_items_data: [ { "description" => "Retainer", "quantity" => "1", "price" => "1000.00", "tax" => "12", "total" => "1120.00" } ],
      total: { "subtotal" => "1000.00", "total_tax" => "120.00", "grand_total" => "1120.00" }
    )
    @purchase_inv_1 = Invoice.create!(
      user: @bob,
      sale_from: @alice_company,
      recipient_company: @bob_company,
      invoice_number: "2026-00001-101",
      invoice_type: "purchase",
      invoice_category: "standard",
      status: "sent",
      currency: "PHP",
      issue_date: Date.current,
      line_items_data: @sale_inv_1.line_items_data,
      total: @sale_inv_1.total
    )

    # Invoice 2: Carol (sale) <-> Alice (purchase)
    @sale_inv_2 = Invoice.create!(
      user: @carol,
      recipient_company: @alice_company,
      invoice_number: "2026-00002-202",
      invoice_type: "sale",
      invoice_category: "standard",
      status: "approved",
      currency: "PHP",
      issue_date: Date.current,
      line_items_data: [ { "description" => "Freight", "quantity" => "1", "price" => "2500.00", "tax" => "12", "total" => "2800.00" } ],
      total: { "subtotal" => "2500.00", "total_tax" => "300.00", "grand_total" => "2800.00" }
    )
    @purchase_inv_2 = Invoice.create!(
      user: @alice,
      sale_from: @carol_company,
      recipient_company: @alice_company,
      invoice_number: "2026-00002-202",
      invoice_type: "purchase",
      invoice_category: "standard",
      status: "approved",
      currency: "PHP",
      issue_date: Date.current,
      line_items_data: @sale_inv_2.line_items_data,
      total: @sale_inv_2.total
    )

    # Invoice 3: Alice's invoice with NO messages (must not appear in inbox)
    @empty_inv = Invoice.create!(
      user: @alice,
      recipient_company: @bob_company,
      invoice_number: "2026-00001-999",
      invoice_type: "sale",
      invoice_category: "standard",
      status: "draft",
      currency: "PHP",
      issue_date: Date.current,
      line_items_data: @sale_inv_1.line_items_data,
      total: @sale_inv_1.total
    )

    # Invoice 4: Unrelated Carol <-> Bob invoice with secret message (must NEVER appear for Alice)
    @unrelated_inv = Invoice.create!(
      user: @carol,
      recipient_company: @bob_company,
      invoice_number: "2026-00009-900",
      invoice_type: "sale",
      invoice_category: "standard",
      status: "sent",
      currency: "PHP",
      issue_date: Date.current,
      line_items_data: @sale_inv_1.line_items_data,
      total: @sale_inv_1.total
    )
    @unrelated_inv.invoice_messages.create!(
      user: @carol,
      sender_role: "sender",
      author_name: @carol.display_name,
      author_company_name: @carol_company.name,
      body: "Top secret third-party message"
    )
  end

  test "redirects unauthenticated users away from /messages" do
    get messages_path
    assert_response :redirect
  end

  test "renders Messages in left sidenav, lists conversations across mirrored invoices newest-first, and links directly to each invoice conversation" do
    # Older message posted by Alice on Invoice 1
    @sale_inv_1.invoice_messages.create!(
      user: @alice,
      sender_role: "sender",
      author_name: @alice.display_name,
      author_company_name: @alice_company.name,
      body: "Please confirm Invoice 101 receipt.",
      created_at: 2.hours.ago
    )

    # Newer message posted by Carol on Carol's sale copy of Invoice 2 (NOT Alice's row!)
    carol_msg = @sale_inv_2.invoice_messages.create!(
      user: @carol,
      sender_role: "sender",
      author_name: @carol.display_name,
      author_company_name: @carol_company.name,
      body: "Updated freight breakdown attached.",
      created_at: 10.minutes.ago
    )
    NotificationService.notify_invoice_message(@sale_inv_2, carol_msg, @carol)

    sign_in @alice
    get messages_path
    assert_response :success
    assert_includes response.headers["Cache-Control"], "no-store"

    # Left sidenav includes Messages and marks it active with unread badge
    assert_select ".app-menu-list li[data-nav-item='messages'].app-active", count: 1
    assert_select ".app-menu-list li[data-nav-item='messages'] a[href=?]", messages_path
    assert_select ".app-menu-list li[data-nav-item='messages'] .badge", text: "1"
    assert_select ".app-menu-list li[data-nav-item='invoices'].app-active", count: 0

    # Shows both active conversations in newest-first order (Invoice 2 first, Invoice 1 second)
    rows = css_select("#messages_threads_list a.msg-thread-row")
    assert_equal 2, rows.size

    assert_equal "message_thread_invoice_#{@purchase_inv_2.id}", rows[0]["id"]
    assert_equal invoice_path(@purchase_inv_2, open_conversation: "true", anchor: "invoice_conversation_section"), rows[0]["href"]
    assert_includes rows[0]["class"], "is-unread"

    assert_equal "message_thread_invoice_#{@sale_inv_1.id}", rows[1]["id"]
    assert_equal invoice_path(@sale_inv_1, open_conversation: "true", anchor: "invoice_conversation_section"), rows[1]["href"]

    # Empty invoice and unrelated third-party conversation are strictly excluded
    refute_includes response.body, @empty_inv.invoice_number
    refute_includes response.body, "Top secret third-party message"

    # Clicking the unread thread opens Alice's invoice and clears its unread invoice_message notification
    get invoice_path(@purchase_inv_2, open_conversation: "true")
    assert_response :success
    assert_equal 0, @alice.reload.unread_invoice_messages_count

    get messages_path
    assert_response :success
    assert_select "#message_thread_invoice_#{@purchase_inv_2.id}.is-unread", count: 0
  end

  test "supports unread, sales, purchases filters and safe search queries" do
    @sale_inv_1.invoice_messages.create!(
      user: @alice,
      sender_role: "sender",
      author_name: @alice.display_name,
      author_company_name: @alice_company.name,
      body: "Checking on Q4 retainer payment."
    )
    carol_msg = @sale_inv_2.invoice_messages.create!(
      user: @carol,
      sender_role: "sender",
      author_name: @carol.display_name,
      author_company_name: @carol_company.name,
      body: "Cargo manifest ready."
    )
    NotificationService.notify_invoice_message(@sale_inv_2, carol_msg, @carol)

    sign_in @alice

    get messages_path(filter: "unread")
    assert_response :success
    assert_select "#messages_threads_list a.msg-thread-row", count: 1
    assert_select "#message_thread_invoice_#{@purchase_inv_2.id}", count: 1

    get messages_path(filter: "sales")
    assert_response :success
    assert_select "#messages_threads_list a.msg-thread-row", count: 1
    assert_select "#message_thread_invoice_#{@sale_inv_1.id}", count: 1

    get messages_path(filter: "purchases")
    assert_response :success
    assert_select "#messages_threads_list a.msg-thread-row", count: 1
    assert_select "#message_thread_invoice_#{@purchase_inv_2.id}", count: 1

    # Search by company name or message content
    get messages_path(q: "Northwind")
    assert_response :success
    assert_select "#messages_threads_list a.msg-thread-row", count: 1
    assert_select "#message_thread_invoice_#{@sale_inv_1.id}", count: 1

    get messages_path(q: "manifest")
    assert_response :success
    assert_select "#messages_threads_list a.msg-thread-row", count: 1
    assert_select "#message_thread_invoice_#{@purchase_inv_2.id}", count: 1

    # Search query XSS escaping
    get messages_path(q: "<script>alert(1)</script>")
    assert_response :success
    assert_select "#messages_empty_state", count: 1
    refute_includes response.body, "<script>alert(1)</script>"
  end

  test "shows attachment preview label for attachment-only messages" do
    msg = @sale_inv_1.invoice_messages.build(
      user: @alice,
      sender_role: "sender",
      author_name: @alice.display_name,
      author_company_name: @alice_company.name,
      body: ""
    )
    msg.attachments.attach(
      io: StringIO.new("%PDF-1.4\n1 0 obj<<>>endobj\ntrailer<<>>\n%%EOF\n"),
      filename: "wire_receipt.pdf",
      content_type: "application/pdf",
      identify: false
    )
    msg.save!

    sign_in @bob
    get messages_path
    assert_response :success
    assert_select "#message_thread_invoice_#{@purchase_inv_1.id}", count: 1
    assert_select "#message_thread_invoice_#{@purchase_inv_1.id} .msg-thread-preview", text: /Sent an attachment \(wire_receipt\.pdf\)/
    assert_select "#message_thread_invoice_#{@purchase_inv_1.id} .msg-attachment-icon", count: 1
  end
end
