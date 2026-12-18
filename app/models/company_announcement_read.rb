# frozen_string_literal: true

class CompanyAnnouncementRead < ApplicationRecord
  belongs_to :company_announcement
  belongs_to :user

  before_validation :set_read_at

  validates :read_at, presence: true
  validates :user_id, uniqueness: { scope: :company_announcement_id }

  private

  def set_read_at
    self.read_at ||= Time.current
  end
end
