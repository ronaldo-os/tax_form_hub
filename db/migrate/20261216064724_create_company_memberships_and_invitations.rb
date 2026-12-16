# frozen_string_literal: true

class CreateCompanyMembershipsAndInvitations < ActiveRecord::Migration[7.2]
  def change
    create_table :company_memberships do |t|
      t.references :company, null: false, foreign_key: { on_delete: :cascade }
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.string :role, null: false, default: "member"
      t.references :invited_by, null: true, foreign_key: { to_table: :users, on_delete: :nullify }
      t.datetime :joined_at, null: false
      t.timestamps
    end

    add_index :company_memberships, [:company_id, :user_id],
              unique: true,
              name: "index_company_memberships_on_company_and_user"
    add_index :company_memberships, [:company_id, :role]

    create_table :company_invitations do |t|
      t.references :company, null: false, foreign_key: { on_delete: :cascade }
      t.references :invited_by, null: true, foreign_key: { to_table: :users, on_delete: :nullify }
      t.references :accepted_by, null: true, foreign_key: { to_table: :users, on_delete: :nullify }
      t.string :email, null: false
      t.string :role, null: false, default: "member"
      t.string :status, null: false, default: "pending"
      t.string :token_digest
      t.datetime :expires_at, null: false
      t.datetime :sent_at
      t.datetime :responded_at
      t.timestamps
    end

    add_index :company_invitations, :token_digest,
              unique: true,
              where: "token_digest IS NOT NULL"
    add_index :company_invitations, [:company_id, :email],
              unique: true,
              where: "status = 'pending'",
              name: "index_company_invitations_unique_pending"
    add_index :company_invitations, [:email, :status]

    reversible do |dir|
      dir.up do
        execute <<~SQL.squish
          INSERT INTO company_memberships (company_id, user_id, role, joined_at, created_at, updated_at)
          SELECT c.id, c.user_id, 'owner', COALESCE(c.created_at, CURRENT_TIMESTAMP), CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
          FROM companies c
          INNER JOIN users u ON u.id = c.user_id
          WHERE c.user_id IS NOT NULL AND (c.anonymized IS FALSE OR c.anonymized IS NULL)
          ON CONFLICT (company_id, user_id) DO NOTHING
        SQL
      end
    end
  end
end
