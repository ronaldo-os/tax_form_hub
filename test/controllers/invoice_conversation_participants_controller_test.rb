# frozen_string_literal: true

require "test_helper"

class InvoiceConversationParticipantsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    Rails.cache.clear

    @sender_owner = User.create!(
      name: "Alice Reyes",
      email: "sender_owner_part_#{SecureRandom.hex(4)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @sender_company = Company.create!(
      name: "Apex Billing Studio",
      country: "Philippines",
      user: @sender_owner
    )
    @sender_owner.update_column(:company_id, @sender_company.id)

    @sender_colleague = User.create!(
      name: "Bob Cruz",
      email: "sender_colleague_#{SecureRandom.hex(4)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @sender_company.company_memberships.create!(
      user: @sender_colleague,
      role: "member",
      invited_by: @sender_owner
    )
    @sender_colleague.update_column(:company_id, @sender_company.id)

    @recipient_owner = User.create!(
      name: "Marco Santos",
      email: "recipient_owner_part_#{SecureRandom.hex(4)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @recipient_company = Company.create!(
      name: "Northwind Retail Corp",
      country: "Philippines",
      user: @recipient_owner
    )
    @recipient_owner.update_column(:company_id, @recipient_company.id)

    @recipient_colleague = User.create!(
      name: "Clara Diaz",
      email: "recipient_colleague_#{SecureRandom.hex(4)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @recipient_company.company_memberships.create!(
      user: @recipient_colleague,
      role: "admin",
      invited_by: @recipient_owner
    )
    @recipient_colleague.update_column(:company_id, @recipient_company.id)

    @outsider = User.create!(
      name: "Eve Outsider",
      email: "outsider_part_#{SecureRandom.hex(4)}@example.com",
      password: "Password123!@#Secure",
      password_confirmation: "Password123!@#Secure"
    )
    @outsider_company = Company.create!(
      name: "Unrelated Corp",
      country: "Philippines",
      user: @outsider
    )
    @outsider.update_column(:company_id, @outsider_company.id)

    @invoice_number = "2026-00001-888"

    @sale_invoice = Invoice.create!(
      user: @sender_owner,
      sale_from: @sender_company,
      recipient_company: @recipient_company,
      invoice_number: @invoice_number,
      invoice_type: "sale",
      invoice_category: "standard",
      status: "sent",
      currency: "PHP",
      issue_date: Date.current,
      line_items_data: [
        { "description" => "Advisory Services", "quantity" => "1", "price" => "10000.00", "tax" => "12", "total" => "11200.00" }
      ],
      total: { "subtotal" => "10000.00", "total_tax" => "1200.00", "grand_total" => "11200.00" }
    )

    @purchase_invoice = Invoice.create!(
      user: @recipient_owner,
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

  test "both sender and recipient can add existing users from their own company, view everyone in the dropdown, and collaborate in the shared thread" do
    # 1. Sender sees Participants button & dropdown showing primary owners and Bob Cruz as addable colleague
    sign_in @sender_owner
    get invoice_path(@sale_invoice)
    assert_response :success

    assert_select "#invoice_participants_toggle_btn #invoice_participants_count", text: "2"
    assert_select "#invoice_participants_popover[hidden]", count: 1
    assert_select "#invoice_participants_list .invoice-participant-name", text: "Alice Reyes"
    assert_select "#invoice_participants_list .invoice-participant-name", text: "Marco Santos"
    assert_select "#invoice_participant_user_id option[value=?]", @sender_colleague.id.to_s
    # Counterparty email must NOT leak in participants popover
    refute_includes response.body, @recipient_owner.email
    # Participants popover stays outside #invoice_card
    assert_select "#invoice_card #invoice_participants_popover", count: 0

    # Sender adds Bob Cruz (same company) -> notifies Bob
    assert_difference -> { InvoiceConversationParticipant.count }, 1 do
      assert_difference -> { @sender_colleague.notifications.where(action: "invoice_conversation_participant_added").count }, 1 do
        post invoice_participants_path(@sale_invoice),
             params: { invoice_conversation_participant: { user_id: @sender_colleague.id } },
             as: :json
      end
    end
    assert_response :created
    assert_includes response.headers["Cache-Control"].to_s, "no-store"
    json = JSON.parse(response.body)
    assert_equal true, json["ok"]
    assert_equal 3, json["count"]
    assert_empty json["addable_colleagues"]

    counterparty_entry = json["participants"].find { |p| p["user_id"] == @recipient_owner.id }
    assert_not_nil counterparty_entry
    assert_nil counterparty_entry["email"], "Counterparty personal email must not be exposed"
    sign_out @sender_owner

    # 2. Recipient adds Clara Diaz (from recipient's company) on their mirrored purchase invoice
    sign_in @recipient_owner
    get invoice_participants_path(@purchase_invoice), headers: { "Accept" => "application/json" }
    assert_response :success
    rec_json = JSON.parse(response.body)
    assert_equal 3, rec_json["count"]
    assert rec_json["participants"].any? { |p| p["user_id"] == @sender_colleague.id && p["email"].nil? }
    assert rec_json["addable_colleagues"].any? { |c| c["user_id"] == @recipient_colleague.id }

    assert_difference -> { InvoiceConversationParticipant.count }, 1 do
      assert_difference -> { @recipient_colleague.notifications.where(action: "invoice_conversation_participant_added").count }, 1 do
        post invoice_participants_path(@purchase_invoice),
             params: { invoice_conversation_participant: { user_id: @recipient_colleague.id } },
             as: :json
      end
    end
    assert_response :created
    assert_equal 4, JSON.parse(response.body)["count"]
    sign_out @recipient_owner

    # 3. Added sender colleague (Bob Cruz) opens the invoice, sees read-only invoice actions (no owner mutations),
    #    sees all 4 participants, and posts a message that notifies Alice, Marco, AND Clara!
    sign_in @sender_colleague
    get invoice_path(@sale_invoice)
    assert_response :success
    assert_select "#invoice_participants_count", text: "4"
    assert_select "a[href=?]", edit_invoice_path(@sale_invoice), count: 0
    assert_select "#view_invoice_send_btn", count: 0

    assert_difference -> { InvoiceMessage.count }, 1 do
      assert_difference -> { @sender_owner.notifications.where(action: "invoice_message").count }, 1 do
        assert_difference -> { @recipient_owner.notifications.where(action: "invoice_message").count }, 1 do
          assert_difference -> { @recipient_colleague.notifications.where(action: "invoice_message").count }, 1 do
            post invoice_messages_path(@sale_invoice),
                 params: { invoice_message: { body: "Hi everyone, Bob from finance here confirming the breakdown." } },
                 as: :json
          end
        end
      end
    end
    assert_response :created
    sign_out @sender_colleague

    # 4. Added recipient colleague (Clara Diaz) sees the conversation on /messages and can open & reply!
    sign_in @recipient_colleague
    get messages_path
    assert_response :success
    assert_includes response.body, @invoice_number
    assert_includes response.body, "Bob from finance here"

    get invoice_path(@purchase_invoice, open_conversation: "true")
    assert_response :success
    assert_select "#invoice_participants_count", text: "4"
    assert_select "#invoice_messages_list .invoice-message-author", text: "Bob Cruz · Apex Billing Studio"
  end

  test "strictly blocks cross-company additions, duplicate additions, outsiders, and unauthorized removals" do
    sign_in @sender_owner

    # Cannot add recipient company user or outsider
    assert_no_difference -> { InvoiceConversationParticipant.count } do
      post invoice_participants_path(@sale_invoice),
           params: { invoice_conversation_participant: { user_id: @recipient_colleague.id } },
           as: :json
    end
    assert_response :unprocessable_entity

    assert_no_difference -> { InvoiceConversationParticipant.count } do
      post invoice_participants_path(@sale_invoice),
           params: { invoice_conversation_participant: { user_id: @outsider.id } },
           as: :json
    end
    assert_response :unprocessable_entity

    # Add sender colleague once, then duplicate attempt fails
    post invoice_participants_path(@sale_invoice),
         params: { invoice_conversation_participant: { user_id: @sender_colleague.id } },
         as: :json
    assert_response :created
    sender_part = InvoiceConversationParticipant.find_by!(invoice: @sale_invoice, user: @sender_colleague)

    assert_no_difference -> { InvoiceConversationParticipant.count } do
      post invoice_participants_path(@sale_invoice),
           params: { invoice_conversation_participant: { user_id: @sender_colleague.id } },
           as: :json
    end
    assert_response :unprocessable_entity
    sign_out @sender_owner

    # Recipient cannot remove a participant added on the sender's side
    sign_in @recipient_owner
    assert_no_difference -> { InvoiceConversationParticipant.count } do
      delete invoice_participant_path(@purchase_invoice, sender_part), as: :json
    end
    assert_response :forbidden
    sign_out @recipient_owner

    # Outsider cannot inspect, add, or remove participants
    sign_in @outsider
    get invoice_participants_path(@sale_invoice), as: :json
    assert_response :not_found

    post invoice_participants_path(@sale_invoice),
         params: { invoice_conversation_participant: { user_id: @outsider.id } },
         as: :json
    assert_response :not_found

    delete invoice_participant_path(@sale_invoice, sender_part), as: :json
    assert_response :not_found
    sign_out @outsider

    # Added participant can leave (self-remove) and immediately loses access
    sign_in @sender_colleague
    assert_difference -> { InvoiceConversationParticipant.count }, -1 do
      delete invoice_participant_path(@sale_invoice, sender_part), as: :json
    end
    assert_response :ok
    assert_equal true, JSON.parse(response.body)["left_conversation"]

    get invoice_path(@sale_invoice)
    assert_redirected_to invoices_path
  end

  test "removing a colleague from their company immediately revokes invoice conversation participant access" do
    participant = @sale_invoice.invoice_conversation_participants.create!(
      user: @sender_colleague,
      company: @sender_company,
      added_by: @sender_owner,
      side: "sender"
    )
    membership = @sender_company.membership_for(@sender_colleague)

    sign_in @sender_owner
    delete company_membership_path(@sender_company, membership)
    sign_out @sender_owner

    assert_nil InvoiceConversationParticipant.find_by(id: participant.id)

    sign_in @sender_colleague
    get invoice_path(@sale_invoice)
    assert_redirected_to invoices_path

    post invoice_messages_path(@sale_invoice),
         params: { invoice_message: { body: "Should be blocked after removal" } },
         as: :json
    assert_response :not_found
  end
end
