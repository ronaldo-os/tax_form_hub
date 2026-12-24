# frozen_string_literal: true

require "test_helper"

class InvoiceMessagesControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    Rails.cache.clear

    @sender = User.create!(
      name: "Alice Reyes",
      email: "sender_conv_#{SecureRandom.hex(4)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @sender_company = Company.create!(
      name: "Apex Billing Studio",
      country: "Philippines",
      user: @sender
    )
    @sender.update!(company: @sender_company)

    @recipient = User.create!(
      name: "Marco Santos",
      email: "recipient_conv_#{SecureRandom.hex(4)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @recipient_company = Company.create!(
      name: "Northwind Retail Corp",
      country: "Philippines",
      user: @recipient
    )
    @recipient.update!(company: @recipient_company)

    @outsider = User.create!(
      name: "Eve Outsider",
      email: "outsider_conv_#{SecureRandom.hex(4)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @outsider_company = Company.create!(
      name: "Third Party Holdings",
      country: "Philippines",
      user: @outsider
    )
    @outsider.update!(company: @outsider_company)

    @invoice_number = "2026-00001-777"

    @sale_invoice = Invoice.create!(
      user: @sender,
      recipient_company: @recipient_company,
      invoice_number: @invoice_number,
      invoice_type: "sale",
      invoice_category: "standard",
      status: "sent",
      currency: "PHP",
      issue_date: Date.current,
      line_items_data: [
        { "description" => "Consulting Retainer", "quantity" => "1", "price" => "5000.00", "tax" => "12", "total" => "5600.00" }
      ],
      total: { "subtotal" => "5000.00", "total_tax" => "600.00", "grand_total" => "5600.00" }
    )

    @purchase_invoice = Invoice.create!(
      user: @recipient,
      sale_from: @sender_company,
      recipient_company: @recipient_company,
      invoice_number: @invoice_number,
      invoice_type: "purchase",
      invoice_category: "standard",
      status: "sent",
      currency: "PHP",
      issue_date: Date.current,
      line_items_data: @sale_invoice.line_items_data,
      total: @sale_invoice.total
    )
  end

  test "renders conversation as a left slide-in drawer with trigger button outside #invoice_card" do
    sign_in @sender
    get invoice_path(@sale_invoice)
    assert_response :success

    # Trigger button rendered in invoice view header
    assert_select "#invoice_show_content button#open_invoice_conversation_btn[aria-controls='invoice_conversation_section']", count: 1
    assert_select "#open_invoice_conversation_btn span", text: "Messages"
    assert_select "#open_invoice_conversation_btn #invoice_conversation_btn_badge.d-none", text: "0"

    # Left slide-in drawer & backdrop present inside #invoice_show_content
    assert_select "#invoice_show_content #invoice_conversation_backdrop", count: 1
    assert_select "#invoice_show_content aside#invoice_conversation_section.invoice-conversation-drawer", count: 1
    assert_select "#invoice_conversation_section button#close_invoice_conversation_btn", count: 1
    assert_select "#invoice_conversation_section h5#invoice_conversation_heading", text: "Northwind Retail Corp"
    assert_select "#invoice_conversation_section .invoice-conversation-subtitle", text: /Conversation/
    assert_select "#invoice_conversation_section #invoice_conversation_empty", count: 1
    assert_select "#invoice_conversation_section form#invoice_message_form[data-ajax-managed='true']", count: 1

    # Strictly excluded from #invoice_card so PDF download never captures chat UI
    assert_select "#invoice_card #invoice_conversation_section", count: 0
  end

  test "sender and recipient share a two-way chronological thread across mirrored sale and purchase invoices with notifications" do
    # 1. Sender posts a message via JSON from the sale invoice view
    sign_in @sender
    assert_difference -> { InvoiceMessage.count }, 1 do
      assert_difference -> { @recipient.notifications.where(action: "invoice_message").count }, 1 do
        post invoice_messages_path(@sale_invoice),
             params: { invoice_message: { body: "Hi Marco, attached the breakdown for Q4 consulting hours." } },
             as: :json
      end
    end

    assert_response :created
    json = JSON.parse(response.body)
    assert_equal true, json["ok"]
    assert_equal 1, json["count"]
    assert_equal "sender", json.dig("message", "sender_role")
    assert_equal "Sender", json.dig("message", "role_label")
    assert_equal "Apex Billing Studio", json.dig("message", "author_company_name")
    assert_equal "Hi Marco, attached the breakdown for Q4 consulting hours.", json.dig("message", "body")

    recipient_notif = @recipient.notifications.where(action: "invoice_message").order(:id).last
    assert_equal "/invoices/#{@purchase_invoice.id}#invoice_conversation_section", recipient_notif.target_url
    assert_includes recipient_notif.title, @invoice_number
    assert_includes recipient_notif.message, "Apex Billing Studio"

    sign_out @sender

    # 2. Recipient views their mirrored purchase invoice and sees the sender's message
    sign_in @recipient
    get invoice_path(@purchase_invoice)
    assert_response :success
    assert_select "#invoice_conversation_count", text: "1"
    assert_select "#invoice_conversation_empty", count: 0
    assert_select "#invoice_messages_list .invoice-message-item.is-counterparty", count: 1
    assert_select "#invoice_messages_list .invoice-message-body",
                  text: "Hi Marco, attached the breakdown for Q4 consulting hours."

    # 3. Recipient replies via HTML form submission on their purchase invoice
    assert_difference -> { InvoiceMessage.count }, 1 do
      assert_difference -> { @sender.notifications.where(action: "invoice_message").count }, 1 do
        post invoice_messages_path(@purchase_invoice),
             params: { invoice_message: { body: "Received, thanks Alice! Processing payment this afternoon." } }
      end
    end
    assert_redirected_to invoice_path(@purchase_invoice, anchor: "invoice_conversation_section")

    sender_notif = @sender.notifications.where(action: "invoice_message").order(:id).last
    assert_equal "/invoices/#{@sale_invoice.id}#invoice_conversation_section", sender_notif.target_url
    assert_includes sender_notif.message, "Northwind Retail Corp"

    sign_out @recipient

    # 4. Sender opens their sale invoice and sees both messages in chronological order
    sign_in @sender
    get invoice_path(@sale_invoice)
    assert_response :success
    assert_select "#invoice_conversation_count", text: "2"
    bodies = css_select("#invoice_messages_list .invoice-message-body").map { |el| el.text.strip }
    assert_equal [
      "Hi Marco, attached the breakdown for Q4 consulting hours.",
      "Received, thanks Alice! Processing payment this afternoon."
    ], bodies
  end

  test "groups consecutive Messenger bubbles cleanly per sender" do
    @sale_invoice.invoice_messages.create!(
      user: @sender,
      sender_role: "sender",
      author_name: @sender.display_name,
      author_company_name: @sender_company.name,
      body: "First note from sender"
    )
    @sale_invoice.invoice_messages.create!(
      user: @sender,
      sender_role: "sender",
      author_name: @sender.display_name,
      author_company_name: @sender_company.name,
      body: "Second consecutive note from sender"
    )
    @purchase_invoice.invoice_messages.create!(
      user: @recipient,
      sender_role: "recipient",
      author_name: @recipient.display_name,
      author_company_name: @recipient_company.name,
      body: "Reply from recipient"
    )

    sign_in @recipient
    get invoice_path(@purchase_invoice)
    assert_response :success

    items = css_select("#invoice_messages_list .invoice-message-item")
    assert_equal 3, items.size

    # First two are consecutive counterparty bubbles (first has is-group-first only; second has is-group-last only)
    assert_includes items[0]["class"], "is-counterparty"
    assert_includes items[0]["class"], "is-group-first"
    refute_includes items[0]["class"], "is-group-last"

    assert_includes items[1]["class"], "is-counterparty"
    refute_includes items[1]["class"], "is-group-first"
    assert_includes items[1]["class"], "is-group-last"

    # Third is recipient's own right-side bubble (no avatar slot or author label)
    assert_includes items[2]["class"], "is-own"
    assert_includes items[2]["class"], "is-group-first"
    assert_includes items[2]["class"], "is-group-last"
    assert_select "#invoice_messages_list .invoice-message-item.is-own .invoice-message-avatar-slot", count: 0
    assert_select "#invoice_messages_list .invoice-message-item.is-own .invoice-message-author", count: 0
  end

  test "draft invoice message does not prematurely notify recipient and becomes shared once sent" do
    draft_sale = Invoice.create!(
      user: @sender,
      recipient_company: @recipient_company,
      invoice_number: "2026-00001-888",
      invoice_type: "sale",
      invoice_category: "standard",
      status: "draft",
      currency: "PHP",
      issue_date: Date.current,
      line_items_data: @sale_invoice.line_items_data,
      total: @sale_invoice.total
    )

    sign_in @sender
    get invoice_path(draft_sale)
    assert_response :success
    assert_select ".invoice-conversation-draft-note", text: /Draft/

    assert_no_difference -> { @recipient.notifications.count } do
      post invoice_messages_path(draft_sale),
           params: { invoice_message: { body: "Please verify PO #4410 upon receipt." } },
           as: :json
    end
    assert_response :created

    # Simulate sending/duplicating the invoice to the recipient
    draft_sale.update!(status: "sent")
    duplicated_purchase = Invoice.create!(
      user: @recipient,
      sale_from: @sender_company,
      recipient_company: @recipient_company,
      invoice_number: "2026-00001-888",
      invoice_type: "purchase",
      invoice_category: "standard",
      status: "sent",
      currency: "PHP",
      issue_date: Date.current,
      line_items_data: draft_sale.line_items_data,
      total: draft_sale.total
    )

    sign_out @sender
    sign_in @recipient
    get invoice_path(duplicated_purchase)
    assert_response :success
    assert_select "#invoice_messages_list .invoice-message-body", text: "Please verify PO #4410 upon receipt."
  end

  test "blocks unauthenticated users and unauthorized third-party IDOR attempts" do
    # Unauthenticated request
    assert_no_difference -> { InvoiceMessage.count } do
      post invoice_messages_path(@sale_invoice),
           params: { invoice_message: { body: "Unauthenticated message" } },
           as: :json
    end
    assert_response :unauthorized

    # Third-party user attempting to post to @sale_invoice
    sign_in @outsider
    assert_no_difference -> { InvoiceMessage.count } do
      post invoice_messages_path(@sale_invoice),
           params: { invoice_message: { body: "IDOR attempt" } },
           as: :json
    end
    assert_response :not_found

    # Recipient attempting to post directly to sender's sale_invoice ID instead of own purchase_invoice
    sign_out @outsider
    sign_in @recipient
    assert_no_difference -> { InvoiceMessage.count } do
      post invoice_messages_path(@sale_invoice),
           params: { invoice_message: { body: "Cross-record write attempt" } },
           as: :json
    end
    assert_response :not_found
  end

  test "validates blank and oversized messages and strictly escapes XSS payloads" do
    sign_in @sender

    # Blank / whitespace-only
    assert_no_difference -> { InvoiceMessage.count } do
      post invoice_messages_path(@sale_invoice),
           params: { invoice_message: { body: "   \n  " } },
           as: :json
    end
    assert_response :unprocessable_entity

    # Oversized (> 2000 chars)
    assert_no_difference -> { InvoiceMessage.count } do
      post invoice_messages_path(@sale_invoice),
           params: { invoice_message: { body: "a" * 2001 } },
           as: :json
    end
    assert_response :unprocessable_entity

    # XSS payload is safely escaped in rendered HTML
    xss_payload = "<script>window.__xss=1</script><img src=x onerror=alert(1)>"
    post invoice_messages_path(@sale_invoice),
         params: { invoice_message: { body: xss_payload } },
         as: :json
    assert_response :created

    get invoice_path(@sale_invoice)
    assert_response :success
    refute_includes response.body, "<script>window.__xss=1</script>"
    assert_includes response.body, "&lt;script&gt;window.__xss=1&lt;/script&gt;"
  end

  test "preserves and anonymizes shared conversation thread when counterparty deletes their account" do
    # Exchange messages on the invoice, then settle/mark paid so sender has no blocking obligations
    sender_msg = @sale_invoice.invoice_messages.create!(
      user: @sender,
      sender_role: "sender",
      author_name: @sender.display_name,
      author_company_name: @sender_company.name,
      body: "Here is the final invoice for settlement."
    )
    recipient_msg = @purchase_invoice.invoice_messages.create!(
      user: @recipient,
      sender_role: "recipient",
      author_name: @recipient.display_name,
      author_company_name: @recipient_company.name,
      body: "Settled via bank wire today."
    )

    @sale_invoice.update!(status: "paid")
    @purchase_invoice.update!(status: "paid")

    # Sender permanently deletes their account
    @sender.permanently_delete_account!

    assert_nil User.find_by(id: @sender.id)
    assert_nil Invoice.find_by(id: @sale_invoice.id)
    assert Invoice.exists?(id: @purchase_invoice.id)

    # Sender's message was re-homed onto recipient's surviving purchase invoice with original author/company preserved
    sender_msg.reload
    assert_equal @purchase_invoice.id, sender_msg.invoice_id
    assert_nil sender_msg.user_id
    assert_equal @sender.display_name, sender_msg.author_name
    assert_equal @sender_company.name, sender_msg.author_company_name
    assert_equal "Here is the final invoice for settlement.", sender_msg.body

    recipient_msg.reload
    assert_equal @purchase_invoice.id, recipient_msg.invoice_id

    # Recipient views their surviving purchase invoice: full thread is intact with original sender/company details, and composer is locked
    sign_in @recipient
    get invoice_path(@purchase_invoice)
    assert_response :success
    assert_select "#invoice_conversation_count", text: "2"
    assert_select "#invoice_conversation_locked", count: 1
    assert_select "form#invoice_message_form", count: 0
    assert_select "#invoice_messages_list .invoice-message-author", text: "#{@sender.display_name} · #{@sender_company.name}"

    # Posting a new message to a locked tombstoned partner thread is rejected
    assert_no_difference -> { InvoiceMessage.count } do
      post invoice_messages_path(@purchase_invoice),
           params: { invoice_message: { body: "Trying to message deleted partner" } },
           as: :json
    end
    assert_response :unprocessable_entity
  end

  test "uploads PDF and image attachments, supports attachment-only messages, and serves authorized downloads with hardened headers" do
    sign_in @sender

    # 1. Attachment-only message (blank body) with a valid PDF and a valid 1x1 PNG
    pdf_upload = build_uploaded_file("payment_receipt.pdf", "application/pdf", minimal_pdf_bytes)
    png_upload = build_uploaded_file("bank_slip.png", "image/png", minimal_png_bytes)

    assert_difference -> { InvoiceMessage.count }, 1 do
      assert_difference -> { @recipient.notifications.where(action: "invoice_message").count }, 1 do
        post invoice_messages_path(@sale_invoice),
             params: {
               invoice_message: {
                 body: "",
                 attachments: [ pdf_upload, png_upload ]
               }
             },
             headers: { "Accept" => "application/json" }
      end
    end

    assert_response :created
    json = JSON.parse(response.body)
    assert_equal true, json["ok"]
    assert_equal "", json.dig("message", "body")
    attachments = json.dig("message", "attachments")
    assert_equal 2, attachments.size

    pdf_meta = attachments.find { |a| a["filename"] == "payment_receipt.pdf" }
    png_meta = attachments.find { |a| a["filename"] == "bank_slip.png" }
    assert_not_nil pdf_meta
    assert_not_nil png_meta
    assert_equal false, pdf_meta["is_image"]
    assert_nil pdf_meta["preview_url"]
    assert_equal true, png_meta["is_image"]
    assert_includes png_meta["preview_url"], "preview=1"

    # Notification describes attachments cleanly when text body is blank
    notif = @recipient.notifications.where(action: "invoice_message").order(:id).last
    assert_includes notif.message, "sent 2 attachments"

    # 2. Sender downloads PDF with strict Content-Disposition: attachment & security headers
    get pdf_meta["download_url"]
    assert_response :success
    assert_match(/\Aattachment;/, response.headers["Content-Disposition"])
    assert_equal "nosniff", response.headers["X-Content-Type-Options"]
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal "default-src 'none'; sandbox", response.headers["Content-Security-Policy"]
    assert_equal "application/pdf", response.media_type
    assert_equal minimal_pdf_bytes, response.body

    # Even if preview=1 is requested on a PDF, server forces Content-Disposition: attachment
    get "#{pdf_meta['download_url']}?preview=1"
    assert_response :success
    assert_match(/\Aattachment;/, response.headers["Content-Disposition"])

    # Previewing a verified raster image with preview=1 serves inline with nosniff + sandbox CSP
    get png_meta["preview_url"]
    assert_response :success
    assert_match(/\Ainline;/, response.headers["Content-Disposition"])
    assert_equal "nosniff", response.headers["X-Content-Type-Options"]
    assert_equal "default-src 'none'; sandbox", response.headers["Content-Security-Policy"]
    assert_equal "image/png", response.media_type

    # 3. Recipient views their purchase invoice, sees both attachments scoped to @purchase_invoice, and downloads cleanly
    sign_out @sender
    sign_in @recipient

    get invoice_path(@purchase_invoice)
    assert_response :success
    assert_select "#invoice_messages_list .invoice-message-file-card", count: 1
    assert_select "#invoice_messages_list .invoice-message-file-name", text: "payment_receipt.pdf"
    assert_select "#invoice_messages_list .invoice-message-image-thumb[alt='bank_slip.png']", count: 1

    msg = InvoiceMessage.order(:id).last
    pdf_att = msg.attachments.attachments.find { |a| a.blob.filename.to_s == "payment_receipt.pdf" }

    get attachment_invoice_message_path(@purchase_invoice, msg, attachment_id: pdf_att.id)
    assert_response :success
    assert_equal minimal_pdf_bytes, response.body

    # 4. IDOR / Unauthenticated access to attachment downloads is strictly blocked
    # Recipient cannot download via sender's sale_invoice ID
    get attachment_invoice_message_path(@sale_invoice, msg, attachment_id: pdf_att.id),
        headers: { "Accept" => "application/json" }
    assert_response :not_found

    # Outsider cannot download from either invoice
    sign_out @recipient
    sign_in @outsider
    get attachment_invoice_message_path(@sale_invoice, msg, attachment_id: pdf_att.id),
        headers: { "Accept" => "application/json" }
    assert_response :not_found
    get attachment_invoice_message_path(@purchase_invoice, msg, attachment_id: pdf_att.id),
        headers: { "Accept" => "application/json" }
    assert_response :not_found

    # Unauthenticated request is rejected
    sign_out @outsider
    get attachment_invoice_message_path(@purchase_invoice, msg, attachment_id: pdf_att.id),
        headers: { "Accept" => "application/json" }
    assert_response :unauthorized
  end

  test "rejects spoofed MIME types, forbidden extensions, active markup in text files, empty files, and >5 attachments" do
    sign_in @sender

    # 1. Spoofed MIME: HTML script disguised as .png with fake image/png Content-Type header
    spoofed_png = build_uploaded_file("evil.png", "image/png", "<html><script>alert(1)</script></html>")
    assert_no_difference -> { InvoiceMessage.count } do
      post invoice_messages_path(@sale_invoice),
           params: { invoice_message: { body: "Check this", attachments: [ spoofed_png ] } },
           headers: { "Accept" => "application/json" }
    end
    assert_response :unprocessable_entity
    assert_includes JSON.parse(response.body)["error"], "does not match"

    # 2. Forbidden SVG file (XSS vector)
    svg_file = build_uploaded_file("diagram.svg", "image/svg+xml", "<svg xmlns='http://www.w3.org/2000/svg' onload='alert(1)'/>")
    assert_no_difference -> { InvoiceMessage.count } do
      post invoice_messages_path(@sale_invoice),
           params: { invoice_message: { body: "", attachments: [ svg_file ] } },
           headers: { "Accept" => "application/json" }
    end
    assert_response :unprocessable_entity
    assert_includes JSON.parse(response.body)["error"], "unsupported file type"

    # 3. Active HTML markup inside .txt file
    html_as_txt = build_uploaded_file("notes.txt", "text/plain", "<!DOCTYPE html><script>alert(1)</script>")
    assert_no_difference -> { InvoiceMessage.count } do
      post invoice_messages_path(@sale_invoice),
           params: { invoice_message: { body: "", attachments: [ html_as_txt ] } },
           headers: { "Accept" => "application/json" }
    end
    assert_response :unprocessable_entity

    # 4. Empty 0-byte PDF file
    empty_pdf = build_uploaded_file("empty.pdf", "application/pdf", "")
    assert_no_difference -> { InvoiceMessage.count } do
      post invoice_messages_path(@sale_invoice),
           params: { invoice_message: { body: "", attachments: [ empty_pdf ] } },
           headers: { "Accept" => "application/json" }
    end
    assert_response :unprocessable_entity
    assert_includes JSON.parse(response.body)["error"], "empty"

    # 5. Exceeding max 5 attachments per message
    six_pdfs = 6.times.map { |i| build_uploaded_file("file_#{i}.pdf", "application/pdf", minimal_pdf_bytes) }
    assert_no_difference -> { InvoiceMessage.count } do
      post invoice_messages_path(@sale_invoice),
           params: { invoice_message: { body: "", attachments: six_pdfs } },
           headers: { "Accept" => "application/json" }
    end
    assert_response :unprocessable_entity
    assert_includes JSON.parse(response.body)["error"], "up to 5 files"

    # 6. Path traversal filename is safely sanitized to basename on valid CSV upload
    traversal_csv = build_uploaded_file("../../etc/quarterly_summary.csv", "text/csv", "item,amount\nRetainer,5000\n")
    assert_difference -> { InvoiceMessage.count }, 1 do
      post invoice_messages_path(@sale_invoice),
           params: { invoice_message: { body: "CSV attached", attachments: [ traversal_csv ] } },
           headers: { "Accept" => "application/json" }
    end
    assert_response :created
    saved_att = JSON.parse(response.body).dig("message", "attachments", 0)
    assert_equal "quarterly_summary.csv", saved_att["filename"]
    assert_equal "text/csv", saved_att["content_type"]
  end

  test "preserves shared message attachments for download after counterparty account deletion" do
    sign_in @sender
    pdf_upload = build_uploaded_file("settlement_proof.pdf", "application/pdf", minimal_pdf_bytes)
    post invoice_messages_path(@sale_invoice),
         params: { invoice_message: { body: "Final receipt", attachments: [ pdf_upload ] } },
         headers: { "Accept" => "application/json" }
    assert_response :created

    msg = InvoiceMessage.order(:id).last
    pdf_att = msg.attachments.attachments.first

    @sale_invoice.update!(status: "paid")
    @purchase_invoice.update!(status: "paid")

    sign_out @sender
    @sender.permanently_delete_account!

    # Surviving recipient can still download historical attachment even though new replies are locked
    sign_in @recipient
    get attachment_invoice_message_path(@purchase_invoice, msg, attachment_id: pdf_att.id)
    assert_response :success
    assert_equal minimal_pdf_bytes, response.body
  end

  test "renders Messages and Activity tabs inside conversation drawer with authorized activities endpoint" do
    sign_in @sender
    get invoice_path(@sale_invoice)
    assert_response :success

    expected_activities_url = activities_path(trackable_type: "Invoice", trackable_id: @sale_invoice.id)

    # Drawer carries safe activities endpoint and renders both tabs & panels
    assert_select "aside#invoice_conversation_section[data-activities-url=?][data-invoice-id=?]",
                  expected_activities_url,
                  @sale_invoice.id.to_s
    assert_select "#invoice_conversation_section [role='tablist']" do
      assert_select "button#invoice_drawer_tab_messages.is-active[aria-selected='true'][aria-controls='invoice_drawer_panel_messages']", text: /Messages/
      assert_select "button#invoice_drawer_tab_activity[aria-selected='false'][aria-controls='invoice_drawer_panel_activity']", text: /Activity/
    end
    assert_select "#invoice_drawer_panel_messages[role='tabpanel']:not([hidden])", count: 1
    assert_select "#invoice_drawer_panel_activity[role='tabpanel'][hidden]", count: 1
    assert_select "#invoice_drawer_panel_activity #invoice_drawer_activity_overview", count: 1
    assert_select "#invoice_drawer_panel_activity #invoice_drawer_payment_section", count: 1
    assert_select "#invoice_drawer_panel_activity #invoice_drawer_history_section", count: 1
    assert_select "#invoice_drawer_panel_activity #invoice_drawer_activity_refresh_btn", count: 1
    assert_select "#invoice_drawer_panel_activity #invoice_drawer_activity_retry_btn", count: 1

    # Activity tab UI must stay outside #invoice_card so PDF exports remain clean
    assert_select "#invoice_card #invoice_drawer_panel_activity", count: 0

    # Fetching the drawer's activities URL returns no-store JSON with timeline & payment summary
    get expected_activities_url, headers: { "Accept" => "application/json" }
    assert_response :success
    assert_includes response.headers["Cache-Control"].to_s, "no-store"
    json = JSON.parse(response.body)
    assert_equal true, json["success"]
    assert_equal @sale_invoice.id, json["trackable_id"]
    assert_not_nil json["payment_summary"]
    assert json["activities"].any? { |a| a["action"] == "invoice_created" }
    sign_out @sender

    # Outsider cannot query the drawer's activities endpoint
    sign_in @outsider
    get expected_activities_url, headers: { "Accept" => "application/json" }
    assert_response :forbidden
  end

  private

  def build_uploaded_file(filename, content_type, content)
    tempfile = Tempfile.new([ "inv_msg_test", File.extname(filename) ], binmode: true)
    tempfile.write(content)
    tempfile.flush
    tempfile.rewind
    @created_tempfiles ||= []
    @created_tempfiles << tempfile
    Rack::Test::UploadedFile.new(
      tempfile.path,
      content_type,
      true,
      original_filename: filename
    )
  end

  def minimal_pdf_bytes
    "%PDF-1.4\n1 0 obj<<>>endobj\ntrailer<<>>\n%%EOF\n"
  end

  def minimal_png_bytes
    Base64.decode64(
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    )
  end

  def teardown
    Array(@created_tempfiles).each do |tf|
      tf.close! unless tf.closed?
    rescue StandardError
      nil
    end
    super
  end
end
