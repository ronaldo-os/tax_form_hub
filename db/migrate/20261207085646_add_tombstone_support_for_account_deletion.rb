# frozen_string_literal: true

class AddTombstoneSupportForAccountDeletion < ActiveRecord::Migration[7.2]
  def change
    change_column_null :companies, :user_id, true
    add_column :companies, :anonymized, :boolean, default: false, null: false
    add_column :companies, :deleted_at, :datetime
    add_index :companies, :anonymized

    change_column_null :payments, :user_id, true

    if table_exists?(:credit_notes)
      change_column_null :credit_notes, :user_id, true
      change_column_null :credit_notes, :created_by_user_id, true
    end
  end
end
