# frozen_string_literal: true

class AddApprovalWorkflowToNetworks < ActiveRecord::Migration[7.2]
  def change
    add_column :networks, :status, :string, default: "approved", null: false
    add_column :networks, :approval_token_digest, :string
    add_column :networks, :approval_sent_at, :datetime
    add_column :networks, :approval_expires_at, :datetime
    add_column :networks, :responded_at, :datetime

    add_index :networks, [:user_id, :status]
    add_index :networks, [:company_id, :status]
    add_index :networks, :approval_token_digest, unique: true
  end
end
