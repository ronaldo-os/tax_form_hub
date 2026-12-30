# frozen_string_literal: true

class FixInvoiceNumberUniquenessScope < ActiveRecord::Migration[7.2]
  def up
    if index_exists?(:invoices, [:user_id, :invoice_number], name: "index_invoices_on_user_and_number_unique")
      remove_index :invoices, name: "index_invoices_on_user_and_number_unique"
    end

    # Seller-issued documents: unique per (user, category, invoice_number)
    add_index :invoices,
              "user_id, COALESCE(invoice_category, 'standard'), invoice_number",
              unique: true,
              where: "user_id IS NOT NULL AND COALESCE(invoice_type, 'sale') = 'sale' AND invoice_number IS NOT NULL AND invoice_number <> ''",
              name: "idx_invoices_unique_sale_number_per_user_category"

    # Buyer-received documents: unique per (user, category, sender company, invoice_number)
    # so identically numbered invoices (e.g. 000-001) from different vendors or deleted/tombstoned
    # accounts never collide with each other or with the recipient's own outgoing sale invoices.
    add_index :invoices,
              "user_id, COALESCE(invoice_category, 'standard'), COALESCE(sale_from_id, 0), invoice_number",
              unique: true,
              where: "user_id IS NOT NULL AND invoice_type = 'purchase' AND invoice_number IS NOT NULL AND invoice_number <> ''",
              name: "idx_invoices_unique_purchase_number_per_vendor"

    # Backfill missing sale_from_id on seller sale invoices from the owner's primary/owned active company
    execute <<~SQL.squish
      UPDATE invoices
      SET sale_from_id = COALESCE(
        (SELECT u.company_id
         FROM users u
         INNER JOIN companies c ON c.id = u.company_id
         WHERE u.id = invoices.user_id AND c.anonymized = FALSE AND c.deleted_at IS NULL),
        (SELECT c2.id
         FROM companies c2
         WHERE c2.user_id = invoices.user_id AND c2.anonymized = FALSE AND c2.deleted_at IS NULL
         ORDER BY c2.id ASC
         LIMIT 1)
      )
      WHERE COALESCE(invoices.invoice_type, 'sale') = 'sale'
        AND invoices.sale_from_id IS NULL
        AND invoices.user_id IS NOT NULL
    SQL

    # Reset any sale invoices left stranded in 'sent' status without a delivered counterpart
    # purchase invoice (caused by the old (user_id, invoice_number) collision on create_and_send)
    # back to 'draft' so the sender can edit, resend, or remove them.
    execute <<~SQL.squish
      UPDATE invoices
      SET status = 'draft',
          updated_at = CURRENT_TIMESTAMP
      WHERE COALESCE(invoices.invoice_type, 'sale') = 'sale'
        AND invoices.status = 'sent'
        AND invoices.user_id IS NOT NULL
        AND invoices.recipient_company_id IS NOT NULL
        AND invoices.recurring_parent_invoice_id IS NULL
        AND EXISTS (
          SELECT 1 FROM companies rc
          WHERE rc.id = invoices.recipient_company_id
            AND rc.anonymized = FALSE
            AND rc.deleted_at IS NULL
        )
        AND NOT EXISTS (
          SELECT 1 FROM invoices p
          WHERE p.invoice_type = 'purchase'
            AND COALESCE(p.invoice_category, 'standard') = COALESCE(invoices.invoice_category, 'standard')
            AND p.invoice_number = invoices.invoice_number
            AND p.recipient_company_id = invoices.recipient_company_id
            AND (invoices.sale_from_id IS NULL OR p.sale_from_id = invoices.sale_from_id)
        )
        AND NOT EXISTS (SELECT 1 FROM payments pay WHERE pay.invoice_id = invoices.id)
        AND NOT EXISTS (SELECT 1 FROM tax_submissions ts WHERE ts.invoice_id = invoices.id)
    SQL
  end

  def down
    if index_exists?(:invoices, name: "idx_invoices_unique_sale_number_per_user_category")
      remove_index :invoices, name: "idx_invoices_unique_sale_number_per_user_category"
    end
    if index_exists?(:invoices, name: "idx_invoices_unique_purchase_number_per_vendor")
      remove_index :invoices, name: "idx_invoices_unique_purchase_number_per_vendor"
    end
  end
end
