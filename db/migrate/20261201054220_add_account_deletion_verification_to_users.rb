class AddAccountDeletionVerificationToUsers < ActiveRecord::Migration[7.2]
  def change
    add_column :users, :account_deletion_token_digest, :string
    add_column :users, :account_deletion_sent_at, :datetime
    add_index :users, :account_deletion_token_digest, unique: true
  end
end
