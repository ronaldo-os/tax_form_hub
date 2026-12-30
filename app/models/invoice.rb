class Invoice < ApplicationRecord
  belongs_to :user, optional: true
  belongs_to :recipient_company, class_name: "Company", optional: true
  belongs_to :sale_from, class_name: "Company", optional: true
  belongs_to :original_invoice, class_name: "Invoice", foreign_key: :credit_note_original_invoice_id, optional: true
  belongs_to :subscription, optional: true

  # Recurring invoice relationships
  # Parent invoice is the original invoice created for a recurring subscription
  belongs_to :recurring_parent_invoice, class_name: "Invoice", optional: true
  # Sub-invoices are monthly invoices linked to the parent
  has_many :recurring_sub_invoices, class_name: "Invoice", foreign_key: :recurring_parent_invoice_id, dependent: :restrict_with_error

  belongs_to :ship_from_location, class_name: "Location", optional: true
  belongs_to :remit_to_location, class_name: "Location", optional: true
  belongs_to :tax_representative_location, class_name: "Location", optional: true
  has_many :credit_notes, class_name: "Invoice", foreign_key: :credit_note_original_invoice_id
  has_many :tax_submissions
  has_many :payments, dependent: :destroy
  has_many :invoice_messages, dependent: :destroy
  has_many :invoice_conversation_participants, dependent: :destroy
  has_many :activities, as: :trackable, dependent: :destroy
  has_many_attached :attachments

  attr_accessor :skip_tax_submissions_sync
  after_update :sync_archived_status, if: :saved_change_to_archived?

  # Explicitly declare attribute types for enums to prevent 'Undeclared attribute type' errors in some contexts
  attribute :invoice_type, :string
  enum invoice_type: { sale: "sale", purchase: "purchase" }
  attribute :invoice_category, :string, default: "standard"
  enum invoice_category: { standard: "standard", credit_note: "credit_note", quote: "quote" }

  after_initialize :set_default_currency, if: :new_record?
  before_validation :normalize_subscription_end_dates

  validates :user, presence: true, on: :create
  validates :currency, inclusion: { in: User::SUPPORTED_CURRENCIES.keys }, allow_blank: true

  validate :attachments_type_allowed
  validate :line_items_tax_selected
  validate :credit_note_number_required
  validate :invoice_number_unique_per_user
  validate :invoice_numbering_structure_valid
  validate :monthly_charge_dates_valid

  def line_items
    return [] if line_items_data.blank?
    line_items_data.reject do |item|
      item.is_a?(Hash) && item.dig('optional_fields', 'hidden_on_parent')
    end
  end

  def grand_total
    total["grand_total"].to_s.delete(',').to_f
  end

  def currency_symbol
    User.currency_symbol(currency)
  end

  def total_paid
    if payments.loaded?
      payments.sum(&:amount).to_f
    elsif payments.any?
      payments.sum(:amount).to_f
    elsif status == "paid"
      grand_total
    else
      0.0
    end
  end

  def remaining_balance
    if status == "paid"
      0.0
    else
      [grand_total - total_paid, 0.0].max.round(2)
    end
  end

  def partially_paid?
    status == "partially_paid"
  end

  def fully_paid?
    status == "paid"
  end

  def payment_status_badge_class
    case status
    when "paid"           then "bg-info-subtle text-info"
    when "partially_paid" then "bg-warning-subtle text-warning-emphasis"
    when "sent"           then "bg-primary-subtle text-primary"
    when "approved"       then "bg-success-subtle text-success"
    when "rejected"       then "bg-danger-subtle text-danger"
    when "draft"          then "bg-secondary-subtle text-body"
    else                       "bg-light text-muted"
    end
  end

  # Locates the mirrored sale/purchase Invoice record belonging to the counterparty
  # so both parties view and post to a single shared conversation thread.
  def counterpart_invoice
    return nil if invoice_number.blank? || recipient_company_id.blank?

    if sale?
      sender_company_ids = [sale_from_id, user&.company_id].compact
      sender_company_ids.concat(Company.where(user_id: user_id).pluck(:id)) if user_id.present?
      sender_company_ids.uniq!
      return nil if sender_company_ids.empty?

      Invoice.where(
        invoice_type: "purchase",
        invoice_category: invoice_category,
        invoice_number: invoice_number,
        recipient_company_id: recipient_company_id,
        sale_from_id: sender_company_ids
      ).where.not(id: id).order(id: :desc).first
    elsif purchase?
      return nil if sale_from_id.blank?

      sender_company = sale_from || Company.find_by(id: sale_from_id)
      possible_user_ids = []
      possible_user_ids << sender_company.user_id if sender_company&.user_id.present?
      possible_user_ids.concat(User.where(company_id: sale_from_id).pluck(:id))
      possible_user_ids.uniq!

      scope = Invoice.where(
        invoice_type: "sale",
        invoice_category: invoice_category,
        invoice_number: invoice_number,
        recipient_company_id: recipient_company_id
      ).where.not(id: id)

      if possible_user_ids.any?
        scope.where("sale_from_id = :sfid OR user_id IN (:uids)", sfid: sale_from_id, uids: possible_user_ids).order(id: :desc).first
      else
        scope.where(sale_from_id: sale_from_id).order(id: :desc).first
      end
    end
  end

  def conversation_invoice_ids
    [id, counterpart_invoice&.id].compact.uniq
  end

  def conversation_messages
    InvoiceMessage.where(invoice_id: conversation_invoice_ids)
                  .includes(:user, attachments_attachments: :blob)
                  .chronological
  end

  def conversation_sender_company
    if purchase?
      sale_from || counterpart_invoice&.user&.company
    else
      sale_from || user&.company || (user_id.present? ? Company.where(user_id: user_id).first : nil)
    end
  end

  def conversation_recipient_company
    recipient_company
  end

  def conversation_counterparty_company
    purchase? ? conversation_sender_company : conversation_recipient_company
  end

  def conversation_counterparty_user
    if purchase?
      conversation_sender_company&.user || counterpart_invoice&.user
    else
      conversation_recipient_company&.user || counterpart_invoice&.user
    end
  end

  def conversation_locked_reason
    if conversation_counterparty_company&.tombstoned?
      "This partner account has been deleted. New messages are disabled."
    end
  end

  def conversation_side_for_invoice
    purchase? ? "recipient" : "sender"
  end

  def conversation_company_for_side(side)
    side.to_s == "recipient" ? conversation_recipient_company : conversation_sender_company
  end

  def conversation_participant_record_for(target_user)
    return nil unless target_user

    invoice_conversation_participants.includes(:company).find_by(user_id: target_user.id)
  end

  def conversation_participant?(target_user)
    return false unless target_user

    record = conversation_participant_record_for(target_user)
    record.present? && record.active_company_member?
  end

  def conversation_accessible_by?(target_user)
    return false unless target_user

    user_id == target_user.id || conversation_participant?(target_user)
  end

  def conversation_side_for(target_user)
    return nil unless target_user
    return conversation_side_for_invoice if user_id == target_user.id

    record = conversation_participant_record_for(target_user)
    return record.side if record&.active_company_member?

    nil
  end

  def conversation_company_for(target_user)
    side = conversation_side_for(target_user)
    side.present? ? conversation_company_for_side(side) : nil
  end

  def conversation_participant_entries
    counterpart = counterpart_invoice
    sale_inv = sale? ? self : counterpart
    purchase_inv = purchase? ? self : counterpart
    sender_company = conversation_sender_company
    recipient_company = conversation_recipient_company

    entries = []
    seen_user_ids = {}

    append_entry = lambda do |user:, company:, side:, is_primary:, target_invoice:, participant_record: nil|
      return if user.blank? || seen_user_ids[user.id]

      seen_user_ids[user.id] = true
      entries << {
        participant_id: participant_record&.id,
        user: user,
        company: company,
        side: side,
        is_primary: is_primary,
        added_by_id: participant_record&.added_by_id,
        company_role: company&.role_for(user),
        target_invoice: target_invoice
      }
    end

    # Primary sender owner
    primary_sender = sale_inv&.user || sender_company&.user
    if primary_sender.present? && !sender_company&.tombstoned?
      append_entry.call(
        user: primary_sender,
        company: sender_company,
        side: "sender",
        is_primary: true,
        target_invoice: sale_inv || self
      )
    end

    # Primary recipient owner (omitted on unsent drafts)
    if status != "draft" || purchase?
      primary_recipient = purchase_inv&.user || recipient_company&.user
      if primary_recipient.present? && !recipient_company&.tombstoned?
        append_entry.call(
          user: primary_recipient,
          company: recipient_company,
          side: "recipient",
          is_primary: true,
          target_invoice: purchase_inv
        )
      end
    end

    # Explicitly added participants across mirrored sale & purchase invoices
    participant_records = InvoiceConversationParticipant
      .where(invoice_id: conversation_invoice_ids)
      .includes(:user, :company, :added_by)
      .chronological
      .to_a

    participant_records.each do |rec|
      next unless rec.active_company_member?
      next if status == "draft" && sale? && rec.recipient_side?

      side_company = rec.company || conversation_company_for_side(rec.side)
      side_invoice = rec.sender_side? ? (sale_inv || self) : (purchase_inv || (purchase? ? self : nil))
      append_entry.call(
        user: rec.user,
        company: side_company,
        side: rec.side,
        is_primary: false,
        target_invoice: side_invoice,
        participant_record: rec
      )
    end

    entries
  end

  def conversation_addable_colleagues_for(actor)
    return [] if actor.blank? || conversation_locked_reason.present?

    actor_side = conversation_side_for(actor)
    return [] if actor_side.blank?

    actor_company = conversation_company_for_side(actor_side)
    return [] unless actor_company.present? && !actor_company.tombstoned? && actor_company.member?(actor)

    existing_user_ids = conversation_participant_entries.map { |entry| entry[:user]&.id }.compact.to_set
    actor_company.roster_memberships.select do |membership|
      membership.user.present? && !existing_user_ids.include?(membership.user_id)
    end
  end

  def can_remove_conversation_participant?(actor, participant_record)
    return false if actor.blank? || participant_record.blank?
    return false unless conversation_invoice_ids.include?(participant_record.invoice_id)

    actor_side = conversation_side_for(actor)
    return false unless actor_side.present? && actor_side == participant_record.side

    primary_ids = [ user_id, counterpart_invoice&.user_id ].compact
    return false if primary_ids.include?(participant_record.user_id)

    return true if participant_record.user_id == actor.id
    return true if user_id == actor.id
    return true if participant_record.added_by_id == actor.id

    actor_company = conversation_company_for_side(actor_side)
    actor_company.present? && actor_company.manager?(actor)
  end

  def conversation_notification_recipients(excluding_user: nil)
    conversation_participant_entries.filter_map do |entry|
      recipient_user = entry[:user]
      target_inv = entry[:target_invoice]
      next if recipient_user.blank? || target_inv.blank?
      next if excluding_user.present? && recipient_user.id == excluding_user.id
      next unless target_inv.conversation_accessible_by?(recipient_user)

      { user: recipient_user, invoice: target_inv, side: entry[:side] }
    end
  end

  # Generate next invoice number for user
  # Format: YYYY-00001-XXX for parent invoices (e.g., 2026-00001-009)
  # Recurring sub-invoices use parent number with sequence (e.g., 2026-00001-009-01, 2026-00001-009-02)
  def self.next_invoice_number_for_user(user, type = "sale", category = "standard", parent_invoice: nil)
    # For sub-invoices of recurring billing, use parent invoice number with sequence
    if parent_invoice.present? && parent_invoice.recurring_parent_invoice_id.nil?
      return next_recurring_sub_invoice_number(parent_invoice)
    end

    effective_type = type.to_s.presence || "sale"
    effective_category = category.to_s.presence || "standard"

    sender_company_ids = if effective_type == "sale" && user.present?
                           ([user.company_id] + user.accessible_companies.pluck(:id)).compact.uniq
                         else
                           []
                         end

    scope = if sender_company_ids.any?
              Invoice.where("COALESCE(invoice_category, 'standard') = ?", effective_category)
                     .where(recurring_parent_invoice_id: nil)
                     .where.not(invoice_number: [nil, ""])
                     .where(
                       "(user_id = :uid AND COALESCE(invoice_type, 'sale') = :itype) OR (sale_from_id IN (:cids))",
                       uid: user.id,
                       itype: effective_type,
                       cids: sender_company_ids
                     )
            else
              user.invoices
                  .where("COALESCE(invoice_type, 'sale') = ?", effective_type)
                  .where("COALESCE(invoice_category, 'standard') = ?", effective_category)
                  .where(recurring_parent_invoice_id: nil)
                  .where.not(invoice_number: [nil, ""])
            end

    existing_numbers = scope.order(:created_at, :id).pluck(:invoice_number)
    default_prefix, default_width = case effective_category
                                    when "quote" then ["Q-000-", 3]
                                    when "credit_note" then ["CN-000-", 3]
                                    else ["000-", 3]
                                    end

    return "#{default_prefix}#{1.to_s.rjust(default_width, '0')}" if existing_numbers.empty?

    existing_set = existing_numbers.to_set
    last_number = existing_numbers.last

    prefix, next_num, pad_width = if (match = last_number.match(/\A(.*?)(\d+)\z/))
                                    [match[1], match[2].to_i + 1, [match[2].length, 3].max]
                                  else
                                    ["#{last_number}-", 1, 3]
                                  end

    candidate = "#{prefix}#{next_num.to_s.rjust(pad_width, '0')}"
    while existing_set.include?(candidate)
      next_num += 1
      candidate = "#{prefix}#{next_num.to_s.rjust(pad_width, '0')}"
    end
    candidate
  end

  # Generate the next sub-invoice number for a parent invoice
  # e.g., if parent is "2026-00001-009", returns "2026-00001-009-01", "2026-00001-009-02", etc.
  def self.next_recurring_sub_invoice_number(parent_invoice)
    raise "Cannot generate sub-invoice number for non-parent invoice" unless parent_invoice.recurring_parent_invoice_id.nil?

    parent_number = parent_invoice.invoice_number
    seq = [
      parent_invoice.recurring_sub_invoices.size + 1,
      parent_invoice.recurring_sub_invoices.maximum(:recurring_sequence_number).to_i + 1
    ].max

    existing_sub_numbers = Invoice.where(user_id: parent_invoice.user_id)
                                  .where("invoice_number LIKE ?", "#{sanitize_sql_like(parent_number)}-%")
                                  .pluck(:invoice_number)
                                  .to_set

    candidate = "#{parent_number}-#{seq.to_s.rjust(2, '0')}"
    while existing_sub_numbers.include?(candidate)
      seq += 1
      candidate = "#{parent_number}-#{seq.to_s.rjust(2, '0')}"
    end
    candidate
  end

  # Check if this invoice is a parent recurring invoice
  def recurring_parent_invoice?
    subscription_id.present? && recurring_parent_invoice_id.nil?
  end

  # Check if this invoice is a sub-invoice of a recurring billing
  def recurring_sub_invoice?
    recurring_parent_invoice_id.present?
  end

  # Check if this invoice has subscription line-items
  def has_subscription_line_items?
    return false if line_items_data.blank?

    line_items_data.any? do |item|
      item.is_a?(Hash) && item['optional_fields'].is_a?(Hash) && 
      item['optional_fields'].keys.any? { |k| k.to_s.start_with?('subscription') }
    end
  end

  # Check if this invoice has recurring price adjustments
  def has_recurring_price_adjustments?
    return false if price_adjustments.blank?
    return false unless price_adjustments.is_a?(Array)

    price_adjustments.any? do |adj|
      next false unless adj.is_a?(Hash)
      freq = adj['frequency'] || adj[:frequency] || (adj['unit'] == 'monthly_charge' || adj[:unit] == 'monthly_charge' ? 'monthly' : nil)
      %w[monthly annually yearly].include?(freq.to_s)
    end
  end

  # Check if this invoice has any recurring elements
  def has_recurring_elements?
    has_subscription_line_items? || has_recurring_price_adjustments?
  end

  # Get subscription line-items from this invoice
  def subscription_line_items
    return [] unless line_items_data.present?

    line_items_data.select do |item|
      item.is_a?(Hash) && item['optional_fields'].is_a?(Hash) && 
      item['optional_fields'].keys.any? { |k| k.to_s.start_with?('subscription') }
    end
  end

  # Get recurring price adjustments from this invoice
  def recurring_price_adjustments
    return [] unless price_adjustments.present? && price_adjustments.is_a?(Array)
    
    price_adjustments.select do |adj|
      next false unless adj.is_a?(Hash)
      freq = adj['frequency'] || adj[:frequency] || (adj['unit'] == 'monthly_charge' || adj[:unit] == 'monthly_charge' ? 'monthly' : nil)
      %w[monthly annually yearly].include?(freq.to_s)
    end
  end

  # Check if this invoice is a subscription contract (parent invoice)
  def subscription_contract?
    has_recurring_elements? && recurring_parent_invoice_id.nil?
  end

  # Check if this invoice is a generated subscription invoice (child)
  def subscription_invoice?
    billing_reference.present? && !has_recurring_elements?
  end

  # Check if subscription is active (not archived, has subscription line items or recurring discounts)
  def subscription_active?(on_date = nil)
    return false unless subscription_contract?
    return false if archived?
    return false if subscription_cancelled?
    return false if user_id.nil? || recipient_company&.tombstoned? || sale_from&.tombstoned?

    total_expected = calculate_total_expected_child_invoices
    if total_expected && total_expected > 0
      return false if recurring_sub_invoices.size >= (total_expected - 1)
    end

    active_sub = subscription_line_items.any? do |item|
      start_d_str = extract_subscription_field(item, 'start_date')
      end_d_str = extract_subscription_field(item, 'end_date')
      start_d_str.present? || end_d_str.present?
    end
    
    active_discount = recurring_price_adjustments.any? do |adj|
      freq = adj['frequency'] || adj[:frequency]
      freq.present? && %w[monthly annually yearly].include?(freq.to_s)
    end

    active_sub || active_discount
  rescue
    false
  end

  def subscription_cancelled?
    return false unless subscription_contract?
    archived? || cancellation_line_item.present?
  end

  def cancellation_line_item
    return nil unless subscription_contract?
    line_items_data.to_a.find do |item|
      item.is_a?(Hash) && item.dig('optional_fields', 'cancellation') && item['description'].to_s.start_with?("Subscription Cancelled")
    end
  end

  def subscription_finished?
    return false unless subscription_contract?
    !subscription_active? && !subscription_cancelled?
  end

  def primary_recurring_item
    if has_subscription_line_items?
      item = subscription_line_items.first
      {
        description: item['description'],
        start_date: extract_subscription_field(item, 'start_date'),
        end_date: extract_subscription_field(item, 'end_date'),
        cycle: extract_subscription_field(item, 'billing_cycle') || 'monthly'
      }
    elsif has_recurring_price_adjustments?
      adj = recurring_price_adjustments.first
      cycle = case adj['frequency']
              when 'annually', 'yearly' then 'annual'
              else 'monthly'
              end
      {
        description: adj['description_edit'],
        start_date: adj['charge_start_date'],
        end_date: adj['charge_end_date'],
        cycle: cycle
      }
    else
      nil
    end
  end

  # Check if subscription is due for billing
  # Due when on_date >= end_date (the current billing period has elapsed)
  def subscription_due_for_billing?(on_date = Date.current)
    return false unless subscription_active?(on_date)
    
    total_expected = calculate_total_expected_child_invoices
    if total_expected
      return false if recurring_sub_invoices.size >= (total_expected - 1)
    end

    primary_item = primary_recurring_item
    return false unless primary_item
    
    start_d_str = primary_item[:start_date]
    cycle = primary_item[:cycle] || 'monthly'
    return false unless start_d_str.present?
    
    start_d = Date.parse(start_d_str) rescue nil
    return false unless start_d
    
    current_sequence = recurring_sub_invoices.size + 1
    
    next_billing_date = start_d
    current_sequence.times do
      next_billing_date = calculate_next_period_date(next_billing_date, cycle)
    end
    
    next_billing_date <= on_date
  end

  def calculate_total_expected_child_invoices
    return nil unless has_recurring_elements?
    
    max_expected = 0

    if has_subscription_line_items?
      subscription_line_items.each do |item|
        start_d_str = extract_subscription_field(item, 'start_date')
        end_d_str = extract_subscription_field(item, 'end_date')
        cycle = extract_subscription_field(item, 'billing_cycle') || 'monthly'
        
        next unless start_d_str.present? && end_d_str.present?

        start_d = Date.parse(start_d_str.to_s) rescue nil
        end_d = Date.parse(end_d_str.to_s) rescue nil

        next unless start_d && end_d && start_d < end_d

        current_d = start_d
        count = 0
        while current_d < end_d
          current_d = calculate_next_period_date(current_d, cycle)
          count += 1
        end
        max_expected = count if count > max_expected
      end
    end

    if has_recurring_price_adjustments?
      recurring_price_adjustments.each do |adj|
        start_d_str = adj['charge_start_date'] || adj[:charge_start_date] || issue_date&.to_s
        end_d_str = adj['charge_end_date'] || adj[:charge_end_date]
        
        freq = adj['frequency'] || adj[:frequency]
        cycle = case freq.to_s
                when 'annually', 'yearly' then 'annual'
                else 'monthly'
                end

        next unless start_d_str.present? && end_d_str.present?

        start_d = Date.parse(start_d_str.to_s) rescue nil
        end_d = Date.parse(end_d_str.to_s) rescue nil

        next unless start_d && end_d && start_d < end_d

        current_d = start_d
        count = 0
        while current_d < end_d
          current_d = calculate_next_period_date(current_d, cycle)
          count += 1
        end
        max_expected = count if count > max_expected
      end
    end

    max_expected > 0 ? max_expected : 0
  end

  # Generate subscription invoices for all elapsed billing periods up to on_date.
  # For example, if billing is monthly, start_date is May 29, end_date is June 29,
  # and on_date is August 29, this generates invoices for June 29 and July 29 periods.
  # Returns an array of all generated invoices.
  def generate_subscription_invoices(on_date = Date.current)
    raise "Cannot generate invoice: not a subscription contract" unless subscription_contract?
    raise "Cannot generate invoice: subscription not active" unless subscription_active?(on_date)
    raise "Cannot generate invoice: not due for billing" unless subscription_due_for_billing?(on_date)

    generated_invoices = []

    # Keep generating invoices while the subscription is due for billing
    while subscription_due_for_billing?(on_date)
      invoice = generate_single_subscription_invoice
      generated_invoices << invoice
      reload # Reload to get updated line_items_data with new end_date
    end

    generated_invoices
  end

  # Generate the next single subscription invoice (one billing period)
  def generate_subscription_invoice(on_date = Date.current)
    raise "Cannot generate invoice: not a subscription contract" unless subscription_contract?
    raise "Cannot generate invoice: subscription not active" unless subscription_active?(on_date)
    raise "Cannot generate invoice: not due for billing" unless subscription_due_for_billing?(on_date)

    generate_single_subscription_invoice
  end

  private def generate_single_subscription_invoice
    # Generate sub-invoice number
    new_invoice_number = Invoice.next_recurring_sub_invoice_number(self)
    
    current_sequence_number = recurring_sub_invoices.count + 1

    primary_item_info = primary_recurring_item
    primary_parent_start_d = primary_item_info && primary_item_info[:start_date].present? ? (Date.parse(primary_item_info[:start_date]) rescue nil) : nil
    primary_cycle = primary_item_info ? (primary_item_info[:cycle] || 'monthly') : 'monthly'
    
    invoice_period_start = primary_parent_start_d || Date.current
    current_sequence_number.times do
      invoice_period_start = calculate_next_period_date(invoice_period_start, primary_cycle)
    end

    parent_changed = false
    updated_parent_line_items = []
    child_line_items_data = []

    line_items_data.each do |item|
      if item.is_a?(Hash) && item['optional_fields'].is_a?(Hash) &&
         item['optional_fields'].keys.any? { |k| k.to_s.start_with?('subscription') }

        if item.dig('optional_fields', 'cancelled')
          updated_parent_line_items << item
          next
        end

        billing_cycle = extract_subscription_field(item, 'billing_cycle') || 'monthly'
        parent_start_d_str = extract_subscription_field(item, 'start_date')
        parent_end_d_str = extract_subscription_field(item, 'end_date')
        
        parent_start_d = parent_start_d_str.present? ? (Date.parse(parent_start_d_str) rescue nil) : nil
        parent_end_d = parent_end_d_str.present? ? (Date.parse(parent_end_d_str) rescue nil) : nil
        
        if parent_start_d && parent_start_d > invoice_period_start
          updated_parent_line_items << item
          next
        end
        
        if parent_end_d && invoice_period_start >= parent_end_d
          updated_parent_line_items << item
          next
        end
        
        new_item = item.deep_dup
        new_item['optional_fields']&.delete('hidden_on_parent')
        
        if parent_start_d
          item_sequence = 0
          temp_date = parent_start_d
          while temp_date < invoice_period_start
            temp_date = calculate_next_period_date(temp_date, billing_cycle)
            item_sequence += 1
          end
          
          # Calculate item specific total payments
          is_mid_cycle = item.dig('optional_fields', 'hidden_on_parent')
          
          parent_idx = item.dig('optional_fields', 'parent_item_index')
          specific_parent = parent_idx.present? ? line_items_data[parent_idx.to_i] : nil
          fallback_end_d_str = specific_parent ? extract_subscription_field(specific_parent, 'end_date') : primary_item_info&.dig(:end_date)
          
          item_end_d_str = is_mid_cycle ? fallback_end_d_str : (parent_end_d_str.presence || primary_item_info&.dig(:end_date))
          
          child_start_d = parent_start_d
          item_sequence.times do
            child_start_d = calculate_next_period_date(child_start_d, billing_cycle)
          end
          child_end_d = calculate_next_period_date(child_start_d, billing_cycle)
          
          if item_end_d_str.present?
            overall_end_d = Date.parse(item_end_d_str) rescue nil
            if overall_end_d && child_end_d > overall_end_d
              child_end_d = overall_end_d
            end
          end
          
          subscription = new_item['optional_fields']['subscription']
          if subscription.is_a?(Hash)
            end_key = subscription.keys.find { |k| k.to_s.include?('end_date') && !k.to_s.include?('overall') } || 'end_date'
            start_key = subscription.keys.find { |k| k.to_s.include?('start_date') } || 'start_date'
            
            # The child's line item reflects its specific billing period
            subscription[start_key] = child_start_d.to_s
            subscription[end_key] = child_end_d.to_s
            
            # Retain the overall end date from the most parent invoice
            if item_end_d_str.present?
              subscription['overall_end_date'] = item_end_d_str
            else
              subscription.delete('overall_end_date')
            end
          end
        end
        
        payment_type = case billing_cycle
                       when 'monthly' then 'Monthly Payment'
                       when 'quarterly' then 'Quarterly Payment'
                       when 'annual' then 'Annual Payment'
                       else 'Payment'
                       end
        
        if parent_start_d
          item_start_d = parent_start_d
          item_end_d = item_end_d_str.present? ? (Date.parse(item_end_d_str) rescue nil) : nil

          display_current_sequence = 1
          temp_d = item_start_d
          while temp_d < child_start_d
            temp_d = calculate_next_period_date(temp_d, billing_cycle)
            display_current_sequence += 1
          end

          if item_end_d
            display_total_payments = 0
            temp_d = item_start_d
            while temp_d < item_end_d
              temp_d = calculate_next_period_date(temp_d, billing_cycle)
              display_total_payments += 1
            end
          else
            display_total_payments = calculate_total_expected_child_invoices || display_current_sequence
          end

          display_total_payments = [display_total_payments, display_current_sequence].max

          current_str = display_current_sequence.to_s.rjust(2, '0')
          total_str = display_total_payments.to_s.rjust(2, '0')
        else
          actual_payment_sequence = current_sequence_number + 1
          total_payments = calculate_total_expected_child_invoices
          total_payments = total_payments && total_payments > 0 ? total_payments : actual_payment_sequence
          current_str = actual_payment_sequence.to_s.rjust(2, '0')
          total_str = total_payments.to_s.rjust(2, '0')
        end
        original_desc = item['description'] || ""
        if original_desc.include?("for Invoice ##{self.invoice_number}")
          original_desc = original_desc.sub(/\s*(- |\n)?.*for Invoice ##{self.invoice_number}.*$/, "")
        end
        new_desc = "#{original_desc}\n#{payment_type} for Invoice ##{self.invoice_number} (#{current_str}/#{total_str})".strip
        
        new_item['description'] = new_desc
        if new_item['total'].blank?
          qty = (new_item['quantity'] || 1).to_s.delete(',').to_f
          prc = new_item['price'].to_s.delete(',').to_f
          tx = new_item['tax'].to_s.delete(',').to_f
          new_item['total'] = ('%.2f' % (qty * prc * (1 + tx / 100.0)))
        end
        
        updated_parent_line_items << item
        child_line_items_data << new_item
      elsif item.is_a?(Hash) && item['optional_fields'].is_a?(Hash) && item['optional_fields']['one_time_charge']
        if !item['optional_fields']['billed']
          target_date_str = item['optional_fields']['target_date']
          target_date = target_date_str.present? ? (Date.parse(target_date_str) rescue nil) : nil
          
          if target_date && target_date > invoice_period_start
            updated_parent_line_items << item
          else
            child_item = item.deep_dup
            child_item['optional_fields']&.delete('hidden_on_parent')
            
            if child_item['total'].blank?
              qty = (child_item['quantity'] || 1).to_f
              prc = child_item['price'].to_f
              tx = child_item['tax'].to_f
              child_item['total'] = ('%.2f' % (qty * prc * (1 + tx / 100.0)))
            end
            
            child_line_items_data << child_item
            
            updated_parent_item = item.deep_dup
            updated_parent_item['optional_fields']['billed'] = true
            updated_parent_line_items << updated_parent_item
            parent_changed = true
          end
        else
          updated_parent_line_items << item
        end
      else
        updated_parent_line_items << item
      end
    end

    child_price_adjustments = price_adjustments.present? ? price_adjustments.map do |adj|
      if %w[monthly annually yearly].include?(adj['frequency'])
        new_adj = adj.deep_dup
        parent_start_d_str = adj['charge_start_date'].presence || primary_item_info&.dig(:start_date)
        billing_cycle = case adj['frequency']
                        when 'annually', 'yearly' then 'annual'
                        else 'monthly'
                        end
        
        parent_start_d = parent_start_d_str.present? ? (Date.parse(parent_start_d_str) rescue nil) : nil
        item_end_d_str = adj['charge_end_date'].presence || primary_item_info&.dig(:end_date)
        item_end_d = item_end_d_str.present? ? (Date.parse(item_end_d_str) rescue nil) : nil
        
        if parent_start_d && parent_start_d > invoice_period_start
          next nil
        end
        
        if item_end_d && invoice_period_start >= item_end_d
          next nil
        end
        
        if parent_start_d
          item_sequence = 0
          temp_date = parent_start_d
          while temp_date < invoice_period_start
            temp_date = calculate_next_period_date(temp_date, billing_cycle)
            item_sequence += 1
          end

          # Calculate item specific total payments
          
          child_start_d = parent_start_d
          item_sequence.times do
            child_start_d = calculate_next_period_date(child_start_d, billing_cycle)
          end
          child_end_d = calculate_next_period_date(child_start_d, billing_cycle)
          
          if item_end_d_str.present?
            overall_end_d = Date.parse(item_end_d_str) rescue nil
            if overall_end_d && child_end_d > overall_end_d
              child_end_d = overall_end_d
            end
          end
          
          new_adj['charge_start_date'] = child_start_d.to_s
          new_adj['charge_end_date'] = child_end_d.to_s
          new_adj['overall_end_date'] = item_end_d_str if item_end_d_str.present?
          
          payment_type = case billing_cycle
                         when 'monthly' then 'Monthly Payment'
                         when 'quarterly' then 'Quarterly Payment'
                         when 'annual' then 'Annual Payment'
                         else 'Payment'
                         end
          
          item_start_d = parent_start_d

          display_current_sequence = 1
          temp_d = item_start_d
          while temp_d < child_start_d
            temp_d = calculate_next_period_date(temp_d, billing_cycle)
            display_current_sequence += 1
          end

          if item_end_d
            display_total_payments = 0
            temp_d = item_start_d
            while temp_d < item_end_d
              temp_d = calculate_next_period_date(temp_d, billing_cycle)
              display_total_payments += 1
            end
          else
            display_total_payments = calculate_total_expected_child_invoices || display_current_sequence
          end

          display_total_payments = [display_total_payments, display_current_sequence].max
          
          current_str = display_current_sequence.to_s.rjust(2, '0')
          total_str = display_total_payments.to_s.rjust(2, '0')
          
          new_desc = "#{payment_type} for Invoice ##{self.invoice_number} (#{current_str}/#{total_str})"
          
          base_desc = new_adj['description_edit'].presence || new_adj['description'].presence || ""
          if base_desc.include?("for Invoice ##{self.invoice_number}")
            base_desc = base_desc.sub(/\s*(- |\n)?.*for Invoice ##{self.invoice_number}.*$/, "").strip
          end

          formatted_desc = base_desc.present? ? "#{base_desc}\n#{new_desc}".strip : new_desc
          new_adj['description_edit'] = formatted_desc
          new_adj['description'] = formatted_desc
        end
        new_adj
      else
        adj.deep_dup
      end
    end.compact : nil

    child_subtotal = 0.0
    child_grand_total = 0.0
    total_tax = 0.0
    tax_breakdown = {}
    
    total_monthly_subscription_value = 0.0
    total_annual_subscription_value = 0.0
    total_subscription_value = 0.0
    
    child_line_items_data.each do |item|
      qty = (item['quantity'] || 1).to_f
      prc = item['price'].to_f
      tx_rate = item['tax'].to_f
      
      base = qty * prc
      # Attempt to determine exact line_total_before_tax if item['total'] already exists
      if item['total'].present?
        # Reverse engineer base from total if tax rate is known, avoiding division by 0
        line_total_before_tax = tx_rate > 0 ? (item['total'].to_f / (1.0 + tx_rate / 100.0)) : item['total'].to_f
      else
        line_total_before_tax = base
      end
      
      item_tax = line_total_before_tax * (tx_rate / 100.0)
      
      child_subtotal += line_total_before_tax
      total_tax += item_tax
      child_grand_total += item['total'].present? ? item['total'].to_f : (line_total_before_tax + item_tax)
      
      tax_name = tx_rate == tx_rate.to_i ? "#{tx_rate.to_i}%" : "#{tx_rate}%"
      
      tax_breakdown[tax_name] ||= { "basis" => 0.0, "tax" => 0.0 }
      tax_breakdown[tax_name]["basis"] += line_total_before_tax
      tax_breakdown[tax_name]["tax"] += item_tax
      
      if item['optional_fields'] && item['optional_fields']['subscription']
        sub_fields = item['optional_fields']['subscription']
        billing_cycle_key = sub_fields.keys.find { |k| k.to_s.include?('billing_cycle') }
        billing_cycle = billing_cycle_key ? sub_fields[billing_cycle_key].to_s.downcase : 'monthly'
        
        monthly_val = 0.0
        annual_val = 0.0
        case billing_cycle
        when 'monthly'
          monthly_val = line_total_before_tax
          annual_val = line_total_before_tax * 12.0
        when 'quarterly'
          monthly_val = line_total_before_tax / 3.0
          annual_val = line_total_before_tax * 4.0
        when 'annual', 'yearly', 'annually'
          monthly_val = line_total_before_tax / 12.0
          annual_val = line_total_before_tax
        else
          monthly_val = line_total_before_tax
          annual_val = line_total_before_tax * 12.0
        end

        total_monthly_subscription_value += monthly_val
        total_annual_subscription_value += annual_val
        total_subscription_value += line_total_before_tax
      end
    end
    
    discount_amount = 0.0
    charge_amount = 0.0
    fixed_tax = 0.0

    (child_price_adjustments || []).each do |adj|
      type = (adj['type'] || "").to_s.strip.downcase
      frequency = (adj['frequency'] || "once").to_s.strip.downcase
      is_percent = (adj['unit'] == "%")
      qty = (adj['amount'] || 0).to_f

      value = 0.0
      if type == "monthly_charge"
        value = is_percent ? total_monthly_subscription_value * (qty / 100.0) : qty
      else
        if is_percent
          if frequency == 'monthly'
            value = total_monthly_subscription_value * (qty / 100.0)
          elsif frequency == 'annually' || frequency == 'yearly'
            value = total_annual_subscription_value * (qty / 100.0)
          elsif frequency != 'once'
            value = total_subscription_value * (qty / 100.0)
          else
            value = child_subtotal * (qty / 100.0)
          end
        else
          value = qty
        end
      end

      adj['total'] = '%.2f' % (type == 'discount' ? -value : value)

      if type == 'discount'
        discount_amount += value
      elsif type == 'charge' || type == 'monthly_charge'
        charge_amount += value
      elsif type == 'fixedtax'
        fixed_tax += value
        tax_breakdown["Fixed Tax"] ||= { "basis" => child_subtotal, "tax" => 0.0 }
        tax_breakdown["Fixed Tax"]["tax"] += value
      end
    end

    adjusted_subtotal = child_subtotal - discount_amount + charge_amount
    child_grand_total = adjusted_subtotal + total_tax + fixed_tax

    # Format the tax_breakdown values nicely
    tax_breakdown.each do |k, v|
      tax_breakdown[k]["basis"] = '%.2f' % v["basis"]
      tax_breakdown[k]["tax"] = '%.2f' % v["tax"]
    end
    
    child_total = {}
    child_total["subtotal"] = '%.2f' % adjusted_subtotal
    child_total["grand_total"] = '%.2f' % child_grand_total
    child_total["tax_breakdown"] = tax_breakdown
    child_total["tax"] = '%.2f' % total_tax
    
    if self.total.is_a?(Hash) && self.total.key?("charge")
      child_total["charge"] = '%.2f' % 0.0 # Don't arbitrarily set charge to subtotal. If there's a recurring global charge it needs its own logic, but default to 0 to prevent bugs.
    end

    # Create the new invoice
    new_invoice = user.invoices.build(
      recipient_company: recipient_company,
      sale_from: sale_from,
      invoice_type: invoice_type,
      invoice_category: invoice_category,
      issue_date: Date.current,
      invoice_number: new_invoice_number,
      currency: currency,
      line_items_data: child_line_items_data,
      recipient_note: recipient_note,
      payment_terms: payment_terms,
      price_adjustments: child_price_adjustments,
      billing_reference: self.invoice_number,
      recurring_parent_invoice_id: id,
      recurring_sequence_number: current_sequence_number,
      total: child_total,
      invoice_info: self.invoice_info,
      status: invoice_type == "sale" ? "sent" : "pending"
    )

    if new_invoice.save
      if new_invoice.attachments.attached?
        ActiveStorage::Attachment.where(record_type: 'Invoice', record_id: new_invoice.id).delete_all
        new_invoice.attachments.reset
      end
      if parent_changed
        self.update_column(:line_items_data, updated_parent_line_items)
      end
      new_invoice
    else
      raise "Failed to generate subscription invoice: #{new_invoice.errors.full_messages.join(', ')}"
    end
  end

  # Calculate next period date based on billing cycle
  def calculate_next_period_date(from_date, cycle)
    case cycle
    when 'monthly'
      from_date >> 1
    when 'quarterly'
      from_date >> 3
    when 'annual'
      from_date >> 12
    else
      from_date >> 1 # Default to monthly
    end
  end

  # Extract subscription field from line item
  def extract_subscription_field(line_item, field_name)
    return nil unless line_item.is_a?(Hash) && line_item['optional_fields'].is_a?(Hash)
    
    subscription = line_item['optional_fields']['subscription']
    return nil unless subscription.is_a?(Hash)
    
    field_name_str = field_name.to_s
    if field_name_str.include?('overall')
      subscription.find { |k, _| k.to_s.include?('overall') }&.last
    elsif field_name_str.include?('end_date') || field_name_str == 'end'
      subscription.find { |k, _| k.to_s.include?('end_date') && !k.to_s.include?('overall') }&.last ||
        subscription.find { |k, _| k.to_s.include?('overall_end_date') }&.last
    else
      subscription.find do |key, _|
        key.to_s.include?(field_name_str)
      end&.last
    end
  end

  # Scope for finding subscription invoices due for billing
  scope :subscription_contracts_due_for_billing, ->(date = Date.current) {
    where(recurring_parent_invoice_id: nil)
      .where(archived: false)
      .where.not(line_items_data: nil)
  }

  # Scope for finding all subscription contracts
  scope :subscription_contracts, -> {
    where(recurring_parent_invoice_id: nil)
  }

  # Scope for finding subscription invoices (generated invoices)
  scope :subscription_invoices, -> {
    where.not(billing_reference: nil)
  }

  def sender_company
    sale_from || user&.company
  end

  def sender_user
    sender_company&.user || user
  end

  def has_associated_credit_note?
    return false unless standard?
    return @has_associated_credit_note if defined?(@has_associated_credit_note)

    @has_associated_credit_note =
      (id.present? && Invoice.exists?(user_id: user_id, credit_note_original_invoice_id: id, invoice_category: "credit_note")) ||
      Invoice.exists?(
        user_id: user_id,
        invoice_number: invoice_number,
        invoice_type: invoice_type,
        sale_from_id: sale_from_id,
        invoice_category: "credit_note"
      )
  end

  def contextual_original_invoice
    return nil unless credit_note?
    
    # First try the direct association if it belongs to the same user
    return original_invoice if original_invoice.present? && original_invoice.user_id == user_id
    
    # Otherwise find by criteria in the same user's scope
    Invoice.find_by(
      user_id: user_id,
      invoice_number: invoice_number,
      invoice_type: invoice_type,
      sale_from_id: sale_from_id,
      invoice_category: "standard"
    )
  end


  def normalize_subscription_end_dates
    return if line_items_data.blank?

    line_items_data.each do |item|
      next unless item.is_a?(Hash)
      optional_fields = item['optional_fields']
      next unless optional_fields.is_a?(Hash)

      subscription = optional_fields['subscription']
      next unless subscription.is_a?(Hash)

      billing_cycle_key = subscription.keys.find { |k| k.to_s.include?('billing_cycle') }
      billing_cycle = subscription[billing_cycle_key] if billing_cycle_key

      start_date_key = subscription.keys.find { |k| k.to_s.include?('start_date') }
      start_date = subscription[start_date_key] if start_date_key

      next if billing_cycle.blank? || start_date.blank?

      expected_end_date = expected_end_date_for(start_date, billing_cycle)
      next unless expected_end_date

      end_date_key = subscription.keys.find { |k| k.to_s.include?('end_date') && !k.to_s.include?('overall') } || 'end_date'
      current_end_date = subscription[end_date_key]

      if current_end_date.blank?
        subscription[end_date_key] = expected_end_date
      end
    end
  end

  def expected_end_date_for(start_date_str, billing_cycle)
    start_date = if start_date_str.is_a?(Date)
                   start_date_str
                 else
                   Date.parse(start_date_str) rescue nil
                 end
    return nil unless start_date

    months = case billing_cycle.to_s
             when 'monthly' then 1
             when 'quarterly' then 3
             when 'annual' then 12
             else nil
             end
    return nil unless months

    (start_date >> months).strftime('%Y-%m-%d')
  end

  # Validate invoice number uniqueness within the proper accounting scope:
  # - Sale documents: unique per (user_id, invoice_category, invoice_number) and sender company
  # - Purchase documents: unique per (user_id, invoice_category, sale_from_id, invoice_number)
  #   so identically numbered invoices from different vendors or deleted accounts never collide
  #   with each other or with the recipient's own outgoing sale invoices.
  def invoice_number_unique_per_user
    return if invoice_number.blank? || user_id.nil?

    effective_type = invoice_type.presence || "sale"
    effective_category = invoice_category.presence || "standard"

    existing = if effective_type == "purchase"
                 Invoice.where(
                   user_id: user_id,
                   invoice_type: "purchase",
                   sale_from_id: sale_from_id,
                   invoice_number: invoice_number
                 ).where("COALESCE(invoice_category, 'standard') = ?", effective_category)
               else
                 Invoice.where(
                   user_id: user_id,
                   invoice_number: invoice_number
                 ).where("COALESCE(invoice_type, 'sale') = 'sale'")
                  .where("COALESCE(invoice_category, 'standard') = ?", effective_category)
               end
    existing = existing.where.not(id: id) if persisted?

    if existing.exists?
      errors.add(:invoice_number, "has already been used for this user")
      return
    end

    if effective_type == "sale" && sale_from_id.present?
      company_conflict = Invoice.where(
        sale_from_id: sale_from_id,
        invoice_number: invoice_number
      ).where("COALESCE(invoice_type, 'sale') = 'sale'")
       .where("COALESCE(invoice_category, 'standard') = ?", effective_category)
      company_conflict = company_conflict.where.not(id: id) if persisted?

      if company_conflict.exists?
        errors.add(:invoice_number, "has already been used by your company")
      end
    end
  end

  # Validate that recurring sub-invoice numbering follows the correct format
  # Parent: YYYY-00001-009, Sub-invoices: YYYY-00001-009-01, YYYY-00001-009-02, etc.
  def invoice_numbering_structure_valid
    return if invoice_number.blank? || invoice_category != 'standard'
    
    if recurring_sub_invoice? && recurring_parent_invoice.present?
      parent_number = recurring_parent_invoice.invoice_number
      expected_prefix = "#{parent_number}-"
      
      unless invoice_number.start_with?(expected_prefix)
        errors.add(:invoice_number, "sub-invoice must follow parent number format (#{expected_prefix}XX)")
      end
      
      # Validate sequence number format (should be 01, 02, 03, etc. or 01-mid)
      sequence_part = invoice_number.sub(expected_prefix, "")
      unless sequence_part =~ /^\d{2}(-mid)?$/
        errors.add(:invoice_number, "sub-invoice sequence must be two digits (01, 02, 03, etc.) with optional -mid suffix")
      end
    end
  end

  def add_subscription_item!(item_hash)
    self.line_items_data ||= []
    self.line_items_data << item_hash
    
    optional_fields = item_hash[:optional_fields] || item_hash['optional_fields'] || {}
    is_hidden = optional_fields[:hidden_on_parent] || optional_fields['hidden_on_parent']
    
    unless is_hidden
      item_total = (item_hash[:price] || item_hash['price']).to_s.delete(',').to_f * (item_hash[:quantity] || item_hash['quantity']).to_s.delete(',').to_f
      
      current_total = self.total || {}
      subtotal = current_total["subtotal"].to_s.delete(',').to_f + item_total
      grand_total = current_total["grand_total"].to_s.delete(',').to_f + item_total
      
      current_total["subtotal"] = '%.2f' % subtotal
      current_total["grand_total"] = '%.2f' % grand_total
      
      self.total = current_total
    end
    
    save!
  end

  private

  def line_items_tax_selected
    return if line_items_data.blank?

    line_items_data.each_with_index do |item, index|
      if item["tax"].blank? || item["tax"].to_s.strip.empty?
        errors.add(:base, "Tax must be selected for line item #{index + 1}")
      end
    end
  end

  def credit_note_number_required
    return unless invoice_category == 'credit_note'
    
    if invoice_number.blank? || invoice_number.to_s.strip.empty?
      errors.add(:invoice_number, "Credit note number is required")
    end
  end

  def sync_archived_status
    return if skip_tax_submissions_sync

    tax_submissions.each do |submission|
      submission.update(archived: archived) if submission.archived != archived
    end
  end

  def attachments_type_allowed
    return if recurring_sub_invoice?
    return unless attachments.attached?

    allowed_types = [ "application/pdf", "image/jpeg", "image/png" ]

    attachments.each do |file|
      unless allowed_types.include?(file.blob.content_type)
        errors.add(:attachments, "must be PDF or image files (JPEG, PNG).")
      end
    end
  end

  def monthly_charge_dates_valid
    return unless price_adjustments.present? && price_adjustments.is_a?(Array)

    price_adjustments.each_with_index do |adjustment, index|
      next unless adjustment.is_a?(Hash)
      freq = adjustment['frequency'] || adjustment[:frequency]
      adj_type = adjustment['type'] || adjustment[:type]
      is_recurring = %w[monthly annually yearly].include?(freq.to_s) || adj_type == 'monthly_charge'
      next unless is_recurring

      start_date = adjustment['charge_start_date'] || adjustment[:charge_start_date]
      end_date = adjustment['charge_end_date'] || adjustment[:charge_end_date]

      if start_date.blank?
        errors.add(:price_adjustments, "at index #{index + 1}: Recurring charge must have a start date")
      end

      if end_date.blank?
        errors.add(:price_adjustments, "at index #{index + 1}: Recurring charge must have an end date")
      end

      if start_date.present? && end_date.present?
        begin
          start_d = Date.parse(start_date.to_s)
          end_d = Date.parse(end_date.to_s)

          if start_d >= end_d
            errors.add(:price_adjustments, "at index #{index + 1}: Recurring charge end date must be after start date")
          end
        rescue Date::Error
          errors.add(:price_adjustments, "at index #{index + 1}: Invalid date format for recurring charge")
        end
      end
    end
  end

  def set_default_currency
    self.currency ||= "PHP"
  end
end
