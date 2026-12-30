# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[7.2].define(version: 2026_12_30_053000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "plpgsql"

  create_table "active_storage_attachments", force: :cascade do |t|
    t.string "name", null: false
    t.string "record_type", null: false
    t.bigint "record_id", null: false
    t.bigint "blob_id", null: false
    t.datetime "created_at", null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", force: :cascade do |t|
    t.string "key", null: false
    t.string "filename", null: false
    t.string "content_type"
    t.text "metadata"
    t.string "service_name", null: false
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.datetime "created_at", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "activities", force: :cascade do |t|
    t.string "trackable_type", null: false
    t.bigint "trackable_id", null: false
    t.bigint "user_id"
    t.string "user_name"
    t.string "user_email"
    t.string "action", null: false
    t.text "description"
    t.jsonb "metadata", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "company_id"
    t.string "company_name"
    t.index ["action"], name: "index_activities_on_action"
    t.index ["company_id"], name: "index_activities_on_company_id"
    t.index ["trackable_type", "trackable_id", "created_at"], name: "index_activities_on_trackable_and_created_at"
    t.index ["trackable_type", "trackable_id"], name: "index_activities_on_trackable"
    t.index ["user_id"], name: "index_activities_on_user_id"
  end

  create_table "companies", force: :cascade do |t|
    t.string "name"
    t.string "website"
    t.string "industry"
    t.string "ownership"
    t.string "address"
    t.string "phone"
    t.text "description"
    t.string "size"
    t.string "share_capital"
    t.string "registration_address"
    t.string "email_address"
    t.string "company_id_type"
    t.string "tax_id_type"
    t.string "gln"
    t.string "company_id_number"
    t.string "tax_id_number"
    t.string "internal_identifier"
    t.bigint "user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "country"
    t.string "slug"
    t.boolean "anonymized", default: false, null: false
    t.datetime "deleted_at"
    t.index ["anonymized"], name: "index_companies_on_anonymized"
    t.index ["slug"], name: "index_companies_on_slug", unique: true
    t.index ["user_id"], name: "index_companies_on_user_id"
  end

  create_table "company_announcement_reads", force: :cascade do |t|
    t.bigint "company_announcement_id", null: false
    t.bigint "user_id", null: false
    t.datetime "read_at", null: false
    t.index ["company_announcement_id", "user_id"], name: "index_company_announcement_reads_uniqueness", unique: true
    t.index ["company_announcement_id"], name: "index_company_announcement_reads_on_company_announcement_id"
    t.index ["user_id"], name: "index_company_announcement_reads_on_user_id"
  end

  create_table "company_announcements", force: :cascade do |t|
    t.bigint "company_id", null: false
    t.bigint "author_id"
    t.string "author_name", null: false
    t.string "title", null: false
    t.text "body", null: false
    t.string "audience", default: "team", null: false
    t.string "category", default: "general", null: false
    t.boolean "pinned", default: false, null: false
    t.datetime "published_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["audience", "published_at"], name: "index_company_announcements_on_audience_and_pub"
    t.index ["author_id"], name: "index_company_announcements_on_author_id"
    t.index ["company_id", "pinned", "published_at"], name: "index_company_announcements_on_company_pin_pub"
    t.index ["company_id"], name: "index_company_announcements_on_company_id"
  end

  create_table "company_invitations", force: :cascade do |t|
    t.bigint "company_id", null: false
    t.bigint "invited_by_id"
    t.bigint "accepted_by_id"
    t.string "email", null: false
    t.string "role", default: "member", null: false
    t.string "status", default: "pending", null: false
    t.string "token_digest"
    t.datetime "expires_at", null: false
    t.datetime "sent_at"
    t.datetime "responded_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["accepted_by_id"], name: "index_company_invitations_on_accepted_by_id"
    t.index ["company_id", "email"], name: "index_company_invitations_unique_pending", unique: true, where: "((status)::text = 'pending'::text)"
    t.index ["company_id"], name: "index_company_invitations_on_company_id"
    t.index ["email", "status"], name: "index_company_invitations_on_email_and_status"
    t.index ["invited_by_id"], name: "index_company_invitations_on_invited_by_id"
    t.index ["token_digest"], name: "index_company_invitations_on_token_digest", unique: true, where: "(token_digest IS NOT NULL)"
  end

  create_table "company_memberships", force: :cascade do |t|
    t.bigint "company_id", null: false
    t.bigint "user_id", null: false
    t.string "role", default: "member", null: false
    t.bigint "invited_by_id"
    t.datetime "joined_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "role"], name: "index_company_memberships_on_company_id_and_role"
    t.index ["company_id", "user_id"], name: "index_company_memberships_on_company_and_user", unique: true
    t.index ["company_id"], name: "index_company_memberships_on_company_id"
    t.index ["invited_by_id"], name: "index_company_memberships_on_invited_by_id"
    t.index ["user_id"], name: "index_company_memberships_on_user_id"
  end

  create_table "credit_notes", force: :cascade do |t|
    t.bigint "invoice_id", null: false
    t.bigint "user_id"
    t.string "credit_note_number", null: false
    t.decimal "credit_amount", precision: 12, scale: 2, null: false
    t.string "currency", null: false
    t.text "reason"
    t.string "status", default: "issued"
    t.date "issue_date", null: false
    t.string "original_invoice_number"
    t.bigint "created_by_user_id"
    t.datetime "created_by_at", default: -> { "CURRENT_TIMESTAMP" }, null: false
    t.jsonb "reference_data", default: {}
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_user_id"], name: "index_credit_notes_on_created_by_user_id"
    t.index ["credit_note_number"], name: "index_credit_notes_on_credit_note_number", unique: true
    t.index ["invoice_id", "status"], name: "index_credit_notes_on_invoice_and_status"
    t.index ["invoice_id"], name: "index_credit_notes_on_invoice_id"
    t.index ["user_id", "created_at"], name: "index_credit_notes_on_user_and_created_at"
    t.index ["user_id"], name: "index_credit_notes_on_user_id"
  end

  create_table "invoice_conversation_participants", force: :cascade do |t|
    t.bigint "invoice_id", null: false
    t.bigint "user_id", null: false
    t.bigint "company_id"
    t.bigint "added_by_id"
    t.string "side", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["added_by_id"], name: "index_invoice_conversation_participants_on_added_by_id"
    t.index ["company_id"], name: "index_invoice_conversation_participants_on_company_id"
    t.index ["invoice_id", "side"], name: "idx_inv_conv_participants_invoice_side"
    t.index ["invoice_id", "user_id"], name: "idx_inv_conv_participants_unique_invoice_user", unique: true
    t.index ["invoice_id"], name: "index_invoice_conversation_participants_on_invoice_id"
    t.index ["user_id", "invoice_id"], name: "idx_inv_conv_participants_user_invoice"
    t.index ["user_id"], name: "index_invoice_conversation_participants_on_user_id"
  end

  create_table "invoice_messages", force: :cascade do |t|
    t.bigint "invoice_id", null: false
    t.bigint "user_id"
    t.string "sender_role", default: "sender", null: false
    t.string "author_name", null: false
    t.string "author_company_name"
    t.text "body", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["invoice_id", "created_at"], name: "index_invoice_messages_on_invoice_id_and_created_at"
    t.index ["invoice_id"], name: "index_invoice_messages_on_invoice_id"
    t.index ["user_id"], name: "index_invoice_messages_on_user_id"
  end

  create_table "invoices", force: :cascade do |t|
    t.bigint "user_id"
    t.bigint "recipient_company_id"
    t.string "invoice_number"
    t.date "issue_date"
    t.string "currency"
    t.jsonb "line_items_data", default: []
    t.jsonb "payment_terms", default: []
    t.jsonb "price_adjustments", default: []
    t.text "recipient_note"
    t.string "delivery_details_country"
    t.string "delivery_details_postbox"
    t.string "delivery_details_street"
    t.string "delivery_details_number"
    t.string "delivery_details_locality_name"
    t.string "delivery_details_zip_code"
    t.string "delivery_details_city"
    t.string "delivery_details_gln"
    t.string "delivery_details_company_name"
    t.string "delivery_details_tax_id"
    t.string "delivery_details_tax_number"
    t.bigint "ship_from_location_id"
    t.bigint "remit_to_location_id"
    t.bigint "tax_representative_location_id"
    t.text "message"
    t.text "footer_notes"
    t.boolean "save_notes_for_future", default: false
    t.boolean "save_footer_notes_for_future", default: false
    t.boolean "save_payment_terms_for_future", default: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "invoice_info", default: {}, null: false
    t.jsonb "total", default: {}, null: false
    t.string "invoice_type"
    t.string "status", default: "draft"
    t.bigint "sale_from_id"
    t.boolean "archived", default: false
    t.string "invoice_category", default: "standard"
    t.bigint "credit_note_original_invoice_id"
    t.bigint "subscription_id"
    t.bigint "recurring_parent_invoice_id"
    t.integer "recurring_sequence_number"
    t.string "billing_reference"
    t.index "user_id, COALESCE(invoice_category, 'standard'::character varying), COALESCE(sale_from_id, (0)::bigint), invoice_number", name: "idx_invoices_unique_purchase_number_per_vendor", unique: true, where: "((user_id IS NOT NULL) AND ((invoice_type)::text = 'purchase'::text) AND (invoice_number IS NOT NULL) AND ((invoice_number)::text <> ''::text))"
    t.index "user_id, COALESCE(invoice_category, 'standard'::character varying), invoice_number", name: "idx_invoices_unique_sale_number_per_user_category", unique: true, where: "((user_id IS NOT NULL) AND ((COALESCE(invoice_type, 'sale'::character varying))::text = 'sale'::text) AND (invoice_number IS NOT NULL) AND ((invoice_number)::text <> ''::text))"
    t.index ["billing_reference"], name: "index_invoices_on_billing_reference"
    t.index ["recipient_company_id", "status"], name: "index_invoices_on_recipient_and_status"
    t.index ["recurring_parent_invoice_id"], name: "index_invoices_on_recurring_parent_id"
    t.index ["remit_to_location_id"], name: "index_invoices_on_remit_to_location_id"
    t.index ["ship_from_location_id"], name: "index_invoices_on_ship_from_location_id"
    t.index ["subscription_id", "issue_date"], name: "index_invoices_on_subscription_id_and_issue_date"
    t.index ["subscription_id"], name: "index_invoices_on_subscription_id"
    t.index ["tax_representative_location_id"], name: "index_invoices_on_tax_representative_location_id"
    t.index ["user_id", "invoice_category", "invoice_type", "status"], name: "index_invoices_on_user_category_type_status"
    t.index ["user_id", "invoice_type", "invoice_category", "archived", "issue_date"], name: "index_invoices_on_user_type_category_archived_date"
    t.index ["user_id"], name: "index_invoices_on_user_id"
  end

  create_table "locations", force: :cascade do |t|
    t.string "location_type"
    t.string "location_name"
    t.string "country"
    t.string "company_name"
    t.string "tax_number"
    t.string "post_box"
    t.string "street"
    t.string "building"
    t.string "additional_street"
    t.string "zip_code"
    t.string "city"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["user_id", "location_type"], name: "index_locations_on_user_and_type"
    t.index ["user_id"], name: "index_locations_on_user_id"
  end

  create_table "networks", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "company_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "status", default: "approved", null: false
    t.string "approval_token_digest"
    t.datetime "approval_sent_at"
    t.datetime "approval_expires_at"
    t.datetime "responded_at"
    t.index ["approval_token_digest"], name: "index_networks_on_approval_token_digest", unique: true
    t.index ["company_id", "status"], name: "index_networks_on_company_id_and_status"
    t.index ["company_id"], name: "index_networks_on_company_id"
    t.index ["user_id", "company_id"], name: "index_networks_on_user_id_and_company_id", unique: true
    t.index ["user_id", "status"], name: "index_networks_on_user_id_and_status"
    t.index ["user_id"], name: "index_networks_on_user_id"
  end

  create_table "notifications", force: :cascade do |t|
    t.bigint "recipient_id", null: false
    t.bigint "actor_id"
    t.string "notifiable_type"
    t.bigint "notifiable_id"
    t.string "category", default: "invoices", null: false
    t.string "action", null: false
    t.string "title", null: false
    t.text "message"
    t.string "target_url"
    t.datetime "read_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_notifications_on_actor_id"
    t.index ["notifiable_type", "notifiable_id"], name: "index_notifications_on_notifiable"
    t.index ["recipient_id", "category"], name: "index_notifications_on_recipient_id_and_category"
    t.index ["recipient_id", "created_at"], name: "index_notifications_on_recipient_id_and_created_at"
    t.index ["recipient_id", "read_at"], name: "index_notifications_on_recipient_id_and_read_at"
    t.index ["recipient_id"], name: "index_notifications_on_recipient_id"
  end

  create_table "payments", force: :cascade do |t|
    t.bigint "invoice_id", null: false
    t.bigint "user_id"
    t.decimal "amount", precision: 12, scale: 2, null: false
    t.string "payment_method", null: false
    t.string "reference_number", null: false
    t.date "payment_date", null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["invoice_id", "payment_date"], name: "index_payments_on_invoice_id_and_payment_date"
    t.index ["invoice_id"], name: "index_payments_on_invoice_id"
    t.index ["user_id"], name: "index_payments_on_user_id"
  end

  create_table "recommendations", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "company_id", null: false
    t.text "text"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_recommendations_on_company_id"
    t.index ["user_id"], name: "index_recommendations_on_user_id"
  end

  create_table "subscriptions", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "recipient_company_id"
    t.bigint "sale_from_company_id"
    t.date "start_date", null: false
    t.date "end_date"
    t.string "status", default: "active", null: false
    t.string "billing_cycle", null: false
    t.date "current_period_start", null: false
    t.date "current_period_end", null: false
    t.date "next_invoice_date", null: false
    t.decimal "quantity", precision: 10, scale: 2, default: "1.0", null: false
    t.decimal "unit_price", precision: 12, scale: 2, null: false
    t.string "currency", default: "USD", null: false
    t.string "description"
    t.jsonb "line_item_data", default: {}, null: false
    t.datetime "last_invoice_generated_at"
    t.integer "renewal_count", default: 0, null: false
    t.jsonb "metadata", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "pending_adjustments", default: []
    t.index ["next_invoice_date"], name: "index_subscriptions_on_next_invoice_date"
    t.index ["recipient_company_id", "status"], name: "index_subscriptions_on_recipient_company_id_and_status"
    t.index ["recipient_company_id"], name: "index_subscriptions_on_recipient_company_id"
    t.index ["sale_from_company_id"], name: "index_subscriptions_on_sale_from_company_id"
    t.index ["user_id", "created_at"], name: "index_subscriptions_on_user_id_and_created_at"
    t.index ["user_id", "next_invoice_date"], name: "index_subscriptions_on_user_id_and_next_invoice_date"
    t.index ["user_id", "status"], name: "index_subscriptions_on_user_id_and_status"
    t.index ["user_id"], name: "index_subscriptions_on_user_id"
  end

  create_table "tax_rates", force: :cascade do |t|
    t.string "name"
    t.decimal "rate"
    t.bigint "company_id"
    t.boolean "custom"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_tax_rates_on_company_id"
  end

  create_table "tax_submissions", force: :cascade do |t|
    t.string "email"
    t.text "details"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "reviewed"
    t.boolean "processed"
    t.boolean "archived"
    t.string "company_name"
    t.bigint "company_id", null: false
    t.bigint "invoice_id", null: false
    t.integer "user_transaction_id"
    t.integer "company_submission_id"
    t.index ["company_id", "archived", "created_at"], name: "index_tax_submissions_on_company_archived_created"
    t.index ["company_id", "company_submission_id"], name: "index_tax_submissions_on_company_id_and_company_submission_id"
    t.index ["company_id"], name: "index_tax_submissions_on_company_id"
    t.index ["email", "archived", "created_at"], name: "index_tax_submissions_on_email_archived_created"
    t.index ["email", "user_transaction_id"], name: "index_tax_submissions_on_email_and_user_transaction_id"
    t.index ["invoice_id"], name: "index_tax_submissions_on_invoice_id"
  end

  create_table "units", force: :cascade do |t|
    t.string "name"
    t.bigint "company_id"
    t.boolean "custom", default: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_units_on_company_id"
  end

  create_table "users", force: :cascade do |t|
    t.string "email", default: "", null: false
    t.string "encrypted_password", default: "", null: false
    t.string "reset_password_token"
    t.datetime "reset_password_sent_at"
    t.datetime "remember_created_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "role", default: "user"
    t.integer "company_id"
    t.string "theme", default: "light"
    t.string "currency", default: "PHP"
    t.string "name"
    t.string "account_deletion_token_digest"
    t.datetime "account_deletion_sent_at"
    t.index ["account_deletion_token_digest"], name: "index_users_on_account_deletion_token_digest", unique: true
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["reset_password_token"], name: "index_users_on_reset_password_token", unique: true
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "activities", "companies"
  add_foreign_key "activities", "users"
  add_foreign_key "companies", "users"
  add_foreign_key "company_announcement_reads", "company_announcements", on_delete: :cascade
  add_foreign_key "company_announcement_reads", "users", on_delete: :cascade
  add_foreign_key "company_announcements", "companies", on_delete: :cascade
  add_foreign_key "company_announcements", "users", column: "author_id", on_delete: :nullify
  add_foreign_key "company_invitations", "companies", on_delete: :cascade
  add_foreign_key "company_invitations", "users", column: "accepted_by_id", on_delete: :nullify
  add_foreign_key "company_invitations", "users", column: "invited_by_id", on_delete: :nullify
  add_foreign_key "company_memberships", "companies", on_delete: :cascade
  add_foreign_key "company_memberships", "users", column: "invited_by_id", on_delete: :nullify
  add_foreign_key "company_memberships", "users", on_delete: :cascade
  add_foreign_key "credit_notes", "invoices"
  add_foreign_key "credit_notes", "users"
  add_foreign_key "credit_notes", "users", column: "created_by_user_id"
  add_foreign_key "invoice_conversation_participants", "companies", on_delete: :nullify
  add_foreign_key "invoice_conversation_participants", "invoices", on_delete: :cascade
  add_foreign_key "invoice_conversation_participants", "users", column: "added_by_id", on_delete: :nullify
  add_foreign_key "invoice_conversation_participants", "users", on_delete: :cascade
  add_foreign_key "invoice_messages", "invoices", on_delete: :cascade
  add_foreign_key "invoice_messages", "users", on_delete: :nullify
  add_foreign_key "invoices", "invoices", column: "credit_note_original_invoice_id"
  add_foreign_key "invoices", "locations", column: "remit_to_location_id"
  add_foreign_key "invoices", "locations", column: "ship_from_location_id"
  add_foreign_key "invoices", "locations", column: "tax_representative_location_id"
  add_foreign_key "invoices", "subscriptions"
  add_foreign_key "invoices", "users"
  add_foreign_key "locations", "users"
  add_foreign_key "networks", "companies"
  add_foreign_key "networks", "users"
  add_foreign_key "notifications", "users", column: "actor_id"
  add_foreign_key "notifications", "users", column: "recipient_id"
  add_foreign_key "payments", "invoices"
  add_foreign_key "payments", "users"
  add_foreign_key "recommendations", "companies"
  add_foreign_key "recommendations", "users"
  add_foreign_key "subscriptions", "companies", column: "recipient_company_id"
  add_foreign_key "subscriptions", "companies", column: "sale_from_company_id"
  add_foreign_key "subscriptions", "users"
  add_foreign_key "tax_rates", "companies"
  add_foreign_key "tax_submissions", "companies"
  add_foreign_key "tax_submissions", "invoices"
  add_foreign_key "units", "companies"
end
