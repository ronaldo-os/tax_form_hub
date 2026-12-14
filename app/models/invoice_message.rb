# frozen_string_literal: true

class InvoiceMessage < ApplicationRecord
  MAX_BODY_LENGTH = 2000
  ROLES = %w[sender recipient].freeze

  belongs_to :invoice
  belongs_to :user, optional: true

  before_validation :normalize_fields

  validates :sender_role, inclusion: { in: ROLES }
  validates :author_name, presence: true, length: { maximum: 150 }
  validates :author_company_name, length: { maximum: 200 }, allow_blank: true
  validates :body,
            presence: { message: "cannot be blank" },
            length: {
              maximum: MAX_BODY_LENGTH,
              too_long: "is too long (maximum is %{count} characters)"
            }

  scope :chronological, -> { order(created_at: :asc, id: :asc) }

  def sender?
    sender_role == "sender"
  end

  def recipient?
    sender_role == "recipient"
  end

  def role_label
    sender? ? "Sender" : "Recipient"
  end

  def display_author_name
    author_name.presence || user&.display_name.presence || "Deleted User"
  end

  def display_company_name
    author_company_name.presence
  end

  def author_initials
    source = display_company_name.presence || display_author_name
    words = source.to_s.scan(/[[:alnum:]]+/)
    initials = if words.size >= 2
                 "#{words[0][0]}#{words[1][0]}"
               elsif words.size == 1
                 words[0][0, 2]
               else
                 "?"
               end
    initials.upcase
  end

  private

  def normalize_fields
    self.author_name = author_name.to_s.delete("\u0000").strip if author_name
    self.author_company_name = author_company_name.to_s.delete("\u0000").strip.presence if author_company_name
    if body
      self.body = body.to_s.delete("\u0000").gsub("\r\n", "\n").gsub("\r", "\n").strip
    end
  end
end
