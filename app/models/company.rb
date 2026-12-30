class Company < ApplicationRecord
  has_one_attached :profile_image
  include ProfileImageValidatable
  has_many :recommendations, dependent: :destroy
  has_many :networks, dependent: :destroy
  has_many :units, dependent: :destroy
  has_many :recipient_invoices, class_name: "Invoice", foreign_key: :recipient_company_id, dependent: :restrict_with_error
  has_many :sale_from_invoices, class_name: "Invoice", foreign_key: :sale_from_id, dependent: :restrict_with_error
  belongs_to :user, optional: true
  has_many :company_memberships, dependent: :destroy
  has_many :members, through: :company_memberships, source: :user
  has_many :company_invitations, dependent: :destroy
  has_many :company_announcements, dependent: :destroy
  has_many :activities, dependent: :nullify

  after_create :ensure_owner_membership

  scope :active, -> { where(anonymized: false, deleted_at: nil) }
  scope :tombstoned, -> { where("anonymized = TRUE OR deleted_at IS NOT NULL") }
  scope :deliverable, -> {
    active.where(
      "EXISTS (SELECT 1 FROM users WHERE users.id = companies.user_id) OR " \
      "EXISTS (SELECT 1 FROM company_memberships INNER JOIN users ON users.id = company_memberships.user_id WHERE company_memberships.company_id = companies.id)"
    )
  }

  INDUSTRIES = [
    [ "Select Industry", "", { disabled: true, selected: true } ],
    [ "Agriculture", "AGRICULTURE" ],
    [ "Academia", "ACADEMIA" ],
    [ "Animal Care", "ANIMAL" ],
    [ "Apparel", "APPAREL" ],
    [ "Banking", "BANKING" ],
    [ "Beauty and Cosmetics", "BEAUTY" ],
    [ "Biotechnology", "BIOTECHNOLOGY" ],
    [ "Business Services", "BUSINESS_SERVICES" ],
    [ "Chemicals", "CHEMICALS" ],
    [ "Communications", "COMMUNICATIONS" ],
    [ "Construction", "CONSTRUCTION" ],
    [ "Consulting", "CONSULTING" ],
    [ "Distribution", "DISTRIBUTION" ],
    [ "Education", "EDUCATION" ],
    [ "Electronics", "ELECTRONICS" ],
    [ "Energy", "ENERGY" ],
    [ "Engineering", "ENGINEERING" ],
    [ "Entertainment", "ENTERTAINMENT" ],
    [ "Environmental", "ENVIRONMENTAL" ],
    [ "Finance", "FINANCE" ],
    [ "Food and Beverage", "FOOD_BEVERAGE" ],
    [ "Government and Public Services", "GOVERNMENT" ],
    [ "Grant and Fundraising", "GRANT" ],
    [ "Healthcare", "HEALTHCARE" ],
    [ "Hospitality", "HOSPITALITY" ],
    [ "HR and Recruitment", "HR" ],
    [ "Insurance", "INSURANCE" ],
    [ "Legal Services", "LEGAL" ],
    [ "Machinery", "MACHINERY" ],
    [ "Manufacturing", "MANUFACTURING" ],
    [ "Media", "MEDIA" ],
    [ "Medical Equipment and Supplies", "MEDICAL_EQUIPMENT_AND_SUPPLIES" ],
    [ "Not for Profit", "NOT_FOR_PROFIT" ],
    [ "Oil and Gas", "OIL_GAS" ],
    [ "Pharmaceutical", "PHARMACEUTICAL" ],
    [ "Real Estate", "REAL_ESTATE" ],
    [ "Recreation", "RECREATION" ],
    [ "Recruitment", "RECRUITMENT" ],
    [ "Research (Non-Academic)", "RESEARCH" ],
    [ "Retail", "RETAIL" ],
    [ "Security Services", "SECURITY" ],
    [ "Shipping", "SHIPPING" ],
    [ "Software and IT", "SOFTWARE" ],
    [ "Technology Hardware", "TECHNOLOGY" ],
    [ "Telecommunications", "TELECOMMUNICATIONS" ],
    [ "Transportation", "TRANSPORTATION" ],
    [ "Travel", "TRAVEL" ],
    [ "Utilities", "UTILITIES" ],
    [ "Other", "OTHER" ]
  ]

  OWNERSHIPS = [
    [ "Select Ownership", "", { disabled: true, selected: true } ],
    [ "Sole Proprietorship", "SOLE" ],
    [ "General Partnership", "GENERAL" ],
    [ "Limited Partnership", "LIMITED" ],
    [ "Association/Non-Profit/NGO", "ASSOCIATION" ],
    [ "Private Limited Company", "PRIVATE_LIMITED" ],
    [ "Public Limited Company", "PUBLIC_LIMITED" ],
    [ "Limited Cooperative", "LIMITED_COOPERATIVE" ],
    [ "Single Member Close Corporation", "SINGLE_MEMBER" ],
    [ "Unincorporated Investment Fund", "UNINCORPORATED_FUND" ],
    [ "Investment Trust", "INVESTMENT_TRUST" ],
    [ "Investment Company with Variable Capital", "INVESTMENT_COMPANY" ],
    [ "Economic Interest Grouping", "ECONOMIC_INTEREST" ],
    [ "Publicly Traded Partnership", "PUBLICLY_TRADED" ],
    [ "Property Company", "PROPERTY_COMPANY" ],
    [ "Single Shareholder Limited Company", "SINGLE_SHAREHOLDER" ],
    [ "Government Owned Corporation", "GOVERNMENT_OWNED" ],
    [ "Unincorporated Association", "UNINCORPORATED_ASSOCIATION" ],
    [ "Incorporated Association", "INCORPORATED_ASSOCIATION" ],
    [ "Independent Contractor", "INDEPENDENT_CONTRACTOR" ],
    [ "Other", "OTHER" ]
  ]

  TAX_ID_TYPES = [
    [ "ABN", "ABN" ],
    [ "BN", "BN" ],
    [ "CST", "CST" ],
    [ "ORG", "ORG" ],
    [ "TAX", "TAX" ],
    [ "TIN", "TIN" ],
    [ "VAT", "VAT" ],
    [ "VSK", "VSK" ],
    [ "Other", "OTHER" ]
  ]

  SIZES = [
    [ "Select Company Size", "", { disabled: true, selected: true } ],
    [ "1 employee (just me)", "ONE" ],
    [ "2-15 employees", "FROM2TO15" ],
    [ "16-49 employees", "FROM16TO49" ],
    [ "50-99 employees", "FROM50TO99" ],
    [ "100-249 employees", "FROM100TO249" ],
    [ "250-499 employees", "FROM250TO499" ],
    [ "500-999 employees", "FROM500TO999" ],
    [ "1000-4999 employees", "FROM1000TO4999" ],
    [ "5000-9999 employees", "FROM5000TO9999" ],
    [ "10,000 or more employees", "FROM10000" ]
  ]

  ID_TYPES = [
    [ "ACN", "ACN" ],
    [ "BN", "BN" ],
    [ "CN", "CN" ],
    [ "CPR", "CPR" ],
    [ "CVR", "CVR" ],
    [ "DIN", "DIN" ],
    [ "KT", "KT" ],
    [ "ORG", "ORG" ],
    [ "SEC", "SEC" ],
    [ "Other", "OTHER" ]
  ]

  COUNTRIES = [
    "Afghanistan", "Albania", "Algeria", "Andorra", "Angola", "Antigua and Barbuda", "Argentina",
    "Armenia", "Australia", "Austria", "Azerbaijan", "Bahamas", "Bahrain", "Bangladesh", "Barbados",
    "Belarus", "Belgium", "Belize", "Benin", "Bhutan", "Bolivia", "Bosnia and Herzegovina", "Botswana",
    "Brazil", "Brunei", "Bulgaria", "Burkina Faso", "Burundi", "Cabo Verde", "Cambodia", "Cameroon",
    "Canada", "Central African Republic", "Chad", "Chile", "China", "Colombia", "Comoros", "Congo (Congo-Brazzaville)",
    "Costa Rica", "Croatia", "Cuba", "Cyprus", "Czech Republic", "Democratic Republic of the Congo", "Denmark",
    "Djibouti", "Dominica", "Dominican Republic", "Ecuador", "Egypt", "El Salvador", "Equatorial Guinea",
    "Eritrea", "Estonia", "Eswatini", "Ethiopia", "Fiji", "Finland", "France", "Gabon", "Gambia", "Georgia",
    "Germany", "Ghana", "Greece", "Grenada", "Guatemala", "Guinea", "Guinea-Bissau", "Guyana", "Haiti",
    "Honduras", "Hungary", "Iceland", "India", "Indonesia", "Iran", "Iraq", "Ireland", "Israel", "Italy",
    "Ivory Coast", "Jamaica", "Japan", "Jordan", "Kazakhstan", "Kenya", "Kiribati", "Kuwait", "Kyrgyzstan",
    "Laos", "Latvia", "Lebanon", "Lesotho", "Liberia", "Libya", "Liechtenstein", "Lithuania", "Luxembourg",
    "Madagascar", "Malawi", "Malaysia", "Maldives", "Mali", "Malta", "Marshall Islands", "Mauritania",
    "Mauritius", "Mexico", "Micronesia", "Moldova", "Monaco", "Mongolia", "Montenegro", "Morocco", "Mozambique",
    "Myanmar (Burma)", "Namibia", "Nauru", "Nepal", "Netherlands", "New Zealand", "Nicaragua", "Niger",
    "Nigeria", "North Korea", "North Macedonia", "Norway", "Oman", "Pakistan", "Palau", "Palestine State",
    "Panama", "Papua New Guinea", "Paraguay", "Peru", "Philippines", "Poland", "Portugal", "Qatar", "Romania",
    "Russia", "Rwanda", "Saint Kitts and Nevis", "Saint Lucia", "Saint Vincent and the Grenadines", "Samoa",
    "San Marino", "Sao Tome and Principe", "Saudi Arabia", "Senegal", "Serbia", "Seychelles", "Sierra Leone",
    "Singapore", "Slovakia", "Slovenia", "Solomon Islands", "Somalia", "South Africa", "South Korea",
    "South Sudan", "Spain", "Sri Lanka", "Sudan", "Suriname", "Sweden", "Switzerland", "Syria", "Taiwan",
    "Tajikistan", "Tanzania", "Thailand", "Timor-Leste", "Togo", "Tonga", "Trinidad and Tobago", "Tunisia",
    "Turkey", "Turkmenistan", "Tuvalu", "Uganda", "Ukraine", "United Arab Emirates", "United Kingdom",
    "United States of America", "Uruguay", "Uzbekistan", "Vanuatu", "Vatican City", "Venezuela", "Vietnam",
    "Yemen", "Zambia", "Zimbabwe"
  ]

  before_save :generate_slug

  def generate_slug
    if name.present?
      base_slug = name.parameterize
      slug_candidate = base_slug
      counter = 1
      while Company.where(slug: slug_candidate).where.not(id: id).exists?
        slug_candidate = "#{base_slug}-#{counter}"
        counter += 1
      end
      self.slug = slug_candidate
    end
  end

  def to_param
    slug
  end

  def tombstoned?
    anonymized? || deleted_at.present?
  end

  def primary_recipient_user
    return nil if tombstoned?
    return user if user_id.present? && user.present?

    company_memberships.joins(:user).includes(:user).ordered_for_roster.first&.user
  end

  def deliverable_recipient?
    !tombstoned? && primary_recipient_user.present?
  end

  def ensure_owner_membership
    return if user_id.blank? || tombstoned?

    company_memberships.find_or_create_by!(user_id: user_id) do |membership|
      membership.role = "owner"
      membership.joined_at = created_at || Time.current
    end
  rescue ActiveRecord::RecordNotUnique
    company_memberships.find_by(user_id: user_id)
  end

  def membership_for(target_user)
    return nil unless target_user

    company_memberships.find_by(user_id: target_user.id)
  end

  def role_for(target_user)
    return nil unless target_user
    return nil if tombstoned?
    return "owner" if user_id.present? && user_id == target_user.id

    membership_for(target_user)&.role
  end

  def permissions_for(target_user)
    CompanyMembership.permissions_for_role(role_for(target_user))
  end

  def can?(target_user, permission)
    return false if target_user.blank? || tombstoned?

    CompanyMembership.role_has_permission?(role_for(target_user), permission)
  end

  def owner?(target_user)
    return false unless target_user

    (user_id.present? && user_id == target_user.id) ||
      company_memberships.exists?(user_id: target_user.id, role: "owner")
  end

  def manager?(target_user)
    return false unless target_user

    owner?(target_user) || company_memberships.exists?(user_id: target_user.id, role: "admin")
  end

  def member?(target_user)
    return false unless target_user

    (user_id.present? && user_id == target_user.id) ||
      company_memberships.exists?(user_id: target_user.id)
  end

  def can_edit_company_info?(target_user)
    can?(target_user, :edit_company_info)
  end

  def can_edit_company_identifiers?(target_user)
    can?(target_user, :edit_company_identifiers)
  end

  def can_edit_profile?(target_user)
    can_edit_company_info?(target_user) || can_edit_company_identifiers?(target_user)
  end

  def can_manage_members?(target_user)
    can?(target_user, :manage_team_members)
  end

  def can_delete?(target_user)
    can?(target_user, :delete_company)
  end

  def assignable_roles_for(actor)
    return [] if actor.blank? || tombstoned?
    return CompanyMembership::ASSIGNABLE_ROLES if can?(actor, :manage_admin_roles)
    return CompanyMembership::ADMIN_ASSIGNABLE_ROLES if can?(actor, :manage_member_roles)

    []
  end

  def can_change_membership_role?(actor, membership)
    return false if actor.blank? || membership.blank? || tombstoned?
    return false unless membership.company_id == id
    return false if membership.owner? || membership.user_id == actor.id
    return true if can?(actor, :manage_admin_roles)

    can?(actor, :manage_member_roles) && !membership.admin?
  end

  def can_remove_membership?(actor, membership)
    return false if actor.blank? || membership.blank? || tombstoned?
    return false unless membership.company_id == id
    return false if membership.owner? || membership.user_id == actor.id
    return true if can?(actor, :manage_admin_roles)

    can?(actor, :manage_team_members) && !membership.admin?
  end

  def can_manage_invitation?(actor, invitation)
    return false if actor.blank? || invitation.blank? || tombstoned?
    return false unless invitation.company_id == id
    return true if can?(actor, :manage_admin_roles)

    can?(actor, :manage_team_members) && invitation.role != "admin"
  end

  def roster_memberships
    ensure_owner_membership if user_id.present? && !tombstoned? && !company_memberships.exists?(user_id: user_id)
    company_memberships.includes(:invited_by, user: { profile_image_attachment: :blob }).ordered_for_roster
  end

  def tombstone_label
    "Deleted Company (ID ##{id})"
  end

  # Deactivates the company account while preserving its real legal/business details
  # in place so surviving counterparty invoices, payments, subscriptions, and tax
  # submissions remain intact for accounting and statutory compliance. The company
  # profile itself becomes inaccessible (showing an unavailable page) and hidden
  # from search, networks, and new connections.
  def deactivate_for_account_deletion!
    ActiveRecord::Base.transaction do
      User.where(company_id: id).update_all(company_id: nil)
      InvoiceConversationParticipant.where(company_id: id).delete_all
      CompanyAnnouncement.where(company_id: id).delete_all
      CompanyInvitation.where(company_id: id).delete_all
      CompanyMembership.where(company_id: id).delete_all
      Network.where(company_id: id).delete_all
      Recommendation.where(company_id: id).delete_all
      TaxRate.where(company_id: id).delete_all
      Unit.where(company_id: id).delete_all

      update_columns(
        user_id: nil,
        anonymized: false,
        deleted_at: Time.current,
        updated_at: Time.current
      )
    end
  end
  alias_method :tombstone_and_anonymize!, :deactivate_for_account_deletion!
end
