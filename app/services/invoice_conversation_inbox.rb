# frozen_string_literal: true

# Aggregates all active invoice conversations for a given user across both their
# own invoices and mirrored counterparty (sale/purchase) invoices in a small,
# constant number of queries (avoiding N+1 lookups).
class InvoiceConversationInbox
  ThreadSummary = Struct.new(
    :invoice,
    :counterparty_company,
    :counterparty_name,
    :counterparty_initials,
    :counterparty_tombstoned,
    :doc_type_label,
    :direction_label,
    :last_message,
    :last_message_at,
    :last_message_is_own,
    :last_message_preview,
    :last_message_has_attachments,
    :message_count,
    :unread_count,
    keyword_init: true
  )

  def self.for_user(user, filter: "all", query: nil)
    new(user).threads(filter: filter, query: query)
  end

  def initialize(user)
    @user = user
  end

  def threads(filter: "all", query: nil)
    all = load_all_threads

    filtered = case filter.to_s
               when "unread"
                 all.select { |t| t.unread_count.positive? }
               when "sales"
                 all.select { |t| t.invoice.sale? }
               when "purchases"
                 all.select { |t| t.invoice.purchase? }
               else
                 all
               end

    q = query.to_s.strip.downcase
    if q.present?
      filtered = filtered.select do |t|
        t.counterparty_name.to_s.downcase.include?(q) ||
          t.invoice.invoice_number.to_s.downcase.include?(q) ||
          t.last_message_preview.to_s.downcase.include?(q) ||
          t.doc_type_label.downcase.include?(q)
      end
    end

    {
      threads: filtered,
      counts: {
        all: all.size,
        unread: all.count { |t| t.unread_count.positive? },
        sales: all.count { |t| t.invoice.sale? },
        purchases: all.count { |t| t.invoice.purchase? },
        total_unread_messages: all.sum(&:unread_count)
      }
    }
  end

  private

  def load_all_threads
    return [] unless @user

    owned_invoices = @user.invoices
                          .includes(
                            :user,
                            recipient_company: { profile_image_attachment: :blob },
                            sale_from: { profile_image_attachment: :blob }
                          )
                          .to_a

    active_participant_invoice_ids = InvoiceConversationParticipant
      .where(user_id: @user.id)
      .includes(:company)
      .select(&:active_company_member?)
      .map(&:invoice_id)
      .uniq

    extra_invoice_ids = active_participant_invoice_ids - owned_invoices.map(&:id)
    participated_invoices = if extra_invoice_ids.any?
                              Invoice.where(id: extra_invoice_ids)
                                     .includes(
                                       :user,
                                       recipient_company: { profile_image_attachment: :blob },
                                       sale_from: { profile_image_attachment: :blob }
                                     )
                                     .to_a
                            else
                              []
                            end

    user_invoices = owned_invoices + participated_invoices
    return [] if user_invoices.empty?

    counterpart_ids_by_invoice_id = resolve_counterpart_ids(user_invoices)
    all_relevant_ids = (user_invoices.map(&:id) + counterpart_ids_by_invoice_id.values.compact).uniq

    messages_by_invoice_id = InvoiceMessage
      .where(invoice_id: all_relevant_ids)
      .includes(:user, attachments_attachments: :blob)
      .order(created_at: :desc, id: :desc)
      .group_by(&:invoice_id)

    unread_counts = @user.notifications
                         .unread
                         .where(action: "invoice_message", notifiable_type: "Invoice", notifiable_id: user_invoices.map(&:id))
                         .group(:notifiable_id)
                         .count

    summaries = user_invoices.filter_map do |inv|
      thread_invoice_ids = [ inv.id, counterpart_ids_by_invoice_id[inv.id] ].compact.uniq
      thread_messages = thread_invoice_ids.flat_map { |iid| messages_by_invoice_id[iid] || [] }
      next if thread_messages.empty?

      thread_messages.sort_by! { |m| [ m.created_at || Time.at(0), m.id.to_i ] }
      last_msg = thread_messages.last

      counterparty = inv.purchase? ? inv.sale_from : inv.recipient_company
      counterparty_name = counterparty&.name.presence || (inv.purchase? ? "Sender" : "Recipient")
      is_own = last_msg.user_id.present? && last_msg.user_id == @user.id
      has_attachments = last_msg.attachments.attached?

      ThreadSummary.new(
        invoice: inv,
        counterparty_company: counterparty,
        counterparty_name: counterparty_name,
        counterparty_initials: initials_for(counterparty_name),
        counterparty_tombstoned: counterparty&.tombstoned? || false,
        doc_type_label: doc_type_label_for(inv),
        direction_label: inv.purchase? ? "Purchase" : "Sale",
        last_message: last_msg,
        last_message_at: last_msg.created_at,
        last_message_is_own: is_own,
        last_message_preview: format_preview(last_msg, is_own: is_own),
        last_message_has_attachments: has_attachments,
        message_count: thread_messages.size,
        unread_count: unread_counts[inv.id].to_i
      )
    end

    summaries.sort_by { |s| [ -(s.last_message_at&.to_f || 0.0), -(s.last_message&.id.to_i || 0) ] }
  end

  def resolve_counterpart_ids(user_invoices)
    mapping = {}

    # 1. Batch-resolve purchase counterparts for user's sale invoices
    sale_invs = user_invoices.select { |i| i.sale? && i.invoice_number.present? && i.recipient_company_id.present? }
    if sale_invs.any?
      sale_owner_ids = sale_invs.map(&:user_id).compact.uniq
      owned_companies_by_owner = Company.where(user_id: sale_owner_ids).pluck(:user_id, :id).each_with_object({}) do |(uid, cid), acc|
        (acc[uid] ||= []) << cid
      end
      sender_cids = (
        [ @user.company_id ] +
        owned_companies_by_owner.values.flatten +
        sale_invs.map(&:sale_from_id) +
        sale_invs.map { |s| s.user&.company_id }
      ).compact.uniq

      if sender_cids.any?
        candidate_purchases = Invoice.where(
          invoice_type: "purchase",
          invoice_number: sale_invs.map(&:invoice_number).uniq,
          recipient_company_id: sale_invs.map(&:recipient_company_id).uniq,
          sale_from_id: sender_cids
        ).select(:id, :invoice_category, :invoice_number, :recipient_company_id, :sale_from_id).order(id: :desc).to_a

        by_key = {}
        candidate_purchases.each do |p|
          key = [ p.invoice_category, p.invoice_number, p.recipient_company_id ]
          (by_key[key] ||= []) << p
        end

        sale_invs.each do |sale|
          allowed_sfids = (
            [ sale.sale_from_id, sale.user&.company_id ] +
            (owned_companies_by_owner[sale.user_id] || [])
          ).compact.uniq
          matches = by_key[[ sale.invoice_category, sale.invoice_number, sale.recipient_company_id ]] || []
          match = matches.find { |p| p.id != sale.id && allowed_sfids.include?(p.sale_from_id) }
          mapping[sale.id] = match.id if match
        end
      end
    end

    # 2. Batch-resolve sale counterparts for user's purchase invoices
    purchase_invs = user_invoices.select { |i| i.purchase? && i.invoice_number.present? && i.sale_from_id.present? && i.recipient_company_id.present? }
    if purchase_invs.any?
      sfids = purchase_invs.map(&:sale_from_id).uniq
      company_owners = Company.where(id: sfids).pluck(:id, :user_id).to_h
      users_by_company = User.where(company_id: sfids).pluck(:company_id, :id).each_with_object({}) do |(cid, uid), acc|
        (acc[cid] ||= []) << uid
      end

      possible_user_ids_by_sfid = sfids.each_with_object({}) do |sfid, acc|
        acc[sfid] = ([ company_owners[sfid] ] + (users_by_company[sfid] || [])).compact.uniq
      end
      all_possible_uids = possible_user_ids_by_sfid.values.flatten.uniq

      scope = Invoice.where(
        invoice_type: "sale",
        invoice_number: purchase_invs.map(&:invoice_number).uniq,
        recipient_company_id: purchase_invs.map(&:recipient_company_id).uniq
      )
      scope = if all_possible_uids.any?
                scope.where("sale_from_id IN (:sfids) OR user_id IN (:uids)", sfids: sfids, uids: all_possible_uids)
              else
                scope.where(sale_from_id: sfids)
              end

      candidate_sales = scope.select(:id, :invoice_category, :invoice_number, :recipient_company_id, :sale_from_id, :user_id).order(id: :desc).to_a

      by_key = {}
      candidate_sales.each do |s|
        key = [ s.invoice_category, s.invoice_number, s.recipient_company_id ]
        (by_key[key] ||= []) << s
      end

      purchase_invs.each do |purchase|
        uids = possible_user_ids_by_sfid[purchase.sale_from_id] || []
        matches = by_key[[ purchase.invoice_category, purchase.invoice_number, purchase.recipient_company_id ]] || []
        match = matches.find do |s|
          s.id != purchase.id && (s.sale_from_id == purchase.sale_from_id || (s.user_id.present? && uids.include?(s.user_id)))
        end
        mapping[purchase.id] = match.id if match
      end
    end

    mapping
  end

  def doc_type_label_for(invoice)
    if invoice.quote?
      "Quote"
    elsif invoice.credit_note?
      "Credit Note"
    else
      "Invoice"
    end
  end

  def initials_for(name)
    words = name.to_s.scan(/[[:alnum:]]+/)
    if words.size >= 2
      "#{words[0][0]}#{words[1][0]}".upcase
    elsif words.size == 1
      words[0][0, 2].upcase
    else
      "?"
    end
  end

  def format_preview(message, is_own:)
    prefix = is_own ? "You: " : ""
    body_text = message.body.to_s.squish
    att_count = message.attachments.attached? ? message.attachments.size : 0

    if body_text.present?
      "#{prefix}#{body_text.truncate(120)}"
    elsif att_count == 1
      fname = InvoiceMessage.sanitize_filename(message.attachments.first.filename.to_s).presence || "file"
      "#{prefix}Sent an attachment (#{fname.truncate(50)})"
    elsif att_count > 1
      "#{prefix}Sent #{att_count} attachments"
    else
      "#{prefix}Sent a message"
    end
  end
end
