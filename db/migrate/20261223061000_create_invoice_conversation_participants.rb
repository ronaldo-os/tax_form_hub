# frozen_string_literal: true

class CreateInvoiceConversationParticipants < ActiveRecord::Migration[7.2]
  def change
    create_table :invoice_conversation_participants do |t|
      t.references :invoice, null: false, foreign_key: { on_delete: :cascade }
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.references :company, null: true, foreign_key: { on_delete: :nullify }
      t.references :added_by, null: true, foreign_key: { to_table: :users, on_delete: :nullify }
      t.string :side, null: false

      t.timestamps
    end

    add_index :invoice_conversation_participants, [ :invoice_id, :user_id ],
              unique: true,
              name: "idx_inv_conv_participants_unique_invoice_user"
    add_index :invoice_conversation_participants, [ :user_id, :invoice_id ],
              name: "idx_inv_conv_participants_user_invoice"
    add_index :invoice_conversation_participants, [ :invoice_id, :side ],
              name: "idx_inv_conv_participants_invoice_side"
  end
end
