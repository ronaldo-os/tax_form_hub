# frozen_string_literal: true

class CreateCompanyAnnouncements < ActiveRecord::Migration[7.2]
  def change
    create_table :company_announcements do |t|
      t.references :company, null: false, foreign_key: { on_delete: :cascade }
      t.references :author, null: true, foreign_key: { to_table: :users, on_delete: :nullify }
      t.string :author_name, null: false
      t.string :title, null: false
      t.text :body, null: false
      t.string :audience, null: false, default: "team"
      t.string :category, null: false, default: "general"
      t.boolean :pinned, null: false, default: false
      t.datetime :published_at, null: false
      t.timestamps
    end

    add_index :company_announcements, [:company_id, :pinned, :published_at],
              name: "index_company_announcements_on_company_pin_pub"
    add_index :company_announcements, [:audience, :published_at],
              name: "index_company_announcements_on_audience_and_pub"

    create_table :company_announcement_reads do |t|
      t.references :company_announcement, null: false, foreign_key: { on_delete: :cascade }
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.datetime :read_at, null: false
    end

    add_index :company_announcement_reads, [:company_announcement_id, :user_id],
              unique: true,
              name: "index_company_announcement_reads_uniqueness"
  end
end
