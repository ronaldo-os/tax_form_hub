# frozen_string_literal: true

class CreateInvoiceMessages < ActiveRecord::Migration[7.2]
  def change
    create_table :invoice_messages do |t|
      t.references :invoice, null: false, foreign_key: { on_delete: :cascade }
      t.references :user, null: true, foreign_key: { on_delete: :nullify }
      t.string :sender_role, null: false, default: "sender"
      t.string :author_name, null: false
      t.string :author_company_name
      t.text :body, null: false
      t.timestamps
    end

    add_index :invoice_messages, [:invoice_id, :created_at]
  end
end
