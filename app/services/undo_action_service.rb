# frozen_string_literal: true

class UndoActionService
  TOKEN_TTL = 10.minutes
  CONSUMED_CACHE_TTL = 15.minutes
  MAX_BULK_IDS = 150
  MAX_LOCATION_SNAPSHOTS = 15
  MAX_NOTIFICATION_SNAPSHOTS = 15
  MAX_TOKEN_BYTES = 2048
  MAX_SESSION_JTIS = 25

  ALLOWED_ACTIONS = %w[
    invoice_archive
    invoice_unarchive
    invoices_bulk_archive
    invoices_bulk_unarchive
    invoices_bulk_status
    tax_submission_update
    tax_submissions_bulk_archive
    tax_submissions_bulk_unarchive
    admin_tax_submission_update
    admin_tax_submissions_bulk_archive
    admin_tax_submissions_bulk_unarchive
    network_remove
    network_add
    notification_mark_read
    notification_mark_unread
    notifications_mark_all_read
    notifications_bulk_mark_read
    notifications_bulk_mark_unread
    notification_destroy
    notifications_bulk_destroy
    location_destroy
    locations_bulk_destroy
    payment_destroy
  ].freeze

  ALLOWED_INVOICE_STATUSES = %w[draft sent pending approved rejected partially_paid paid].freeze
  ALLOWED_TAX_FIELDS = %w[reviewed processed archived].freeze
  ALLOWED_LOCATION_ATTRS = %w[
    location_type location_name country company_name tax_number
    post_box street building additional_street zip_code city
  ].freeze
  ALLOWED_NOTIFIABLE_TYPES = %w[Invoice TaxSubmission Company Network Subscription].freeze

  Result = Struct.new(:success?, :message, :return_to, :consumed_jti, keyword_init: true)

  class << self
    def generate_token(user:, action:, data:, return_to: nil)
      return nil unless user&.id && ALLOWED_ACTIONS.include?(action.to_s)
      return nil unless data.is_a?(Hash)

      payload = {
        "jti" => SecureRandom.hex(16),
        "uid" => user.id,
        "act" => action.to_s,
        "data" => deep_stringify_primitives(data),
        "ret" => sanitize_return_path(return_to)
      }

      token = verifier.generate(payload, expires_in: TOKEN_TTL, purpose: :undo_action)
      return nil if token.bytesize > MAX_TOKEN_BYTES

      token
    rescue StandardError => e
      Rails.logger.error "[UndoActionService] Failed to generate token: #{e.class} - #{e.message}"
      nil
    end

    def perform!(token:, user:, consumed_jtis: [])
      return failure("You must be signed in to undo this action.") unless user&.id
      return failure("Undo action is missing or invalid.") if token.blank? || token.to_s.bytesize > (MAX_TOKEN_BYTES + 256)

      payload = verify_token(token.to_s)
      return failure("This undo action has expired or is no longer valid.") unless payload.is_a?(Hash)

      action = payload["act"].to_s
      token_uid = payload["uid"]
      jti = payload["jti"].to_s
      data = payload["data"]
      return_to = sanitize_return_path(payload["ret"])

      unless ALLOWED_ACTIONS.include?(action) && jti.match?(/\A[0-9a-f]{32}\z/) && data.is_a?(Hash)
        return failure("This undo action is invalid.", return_to: return_to)
      end

      unless token_uid == user.id
        return failure("You are not authorized to undo this action.", return_to: return_to)
      end

      if token_consumed?(jti, consumed_jtis)
        return failure("This action has already been undone.", return_to: return_to)
      end

      result = execute_action(action, data, user, return_to)
      if result.success?
        mark_token_consumed!(jti)
        Result.new(
          success?: true,
          message: result.message,
          return_to: result.return_to,
          consumed_jti: jti
        )
      else
        result
      end
    rescue StandardError => e
      Rails.logger.error "[UndoActionService] Failed to perform undo: #{e.class} - #{e.message}"
      failure("Unable to undo the previous action.")
    end

    def sanitize_return_path(path, fallback: "/")
      raw = path.to_s.strip
      return fallback if raw.blank?
      return fallback if raw.match?(/[\r\n\t]/) || raw.start_with?("//")

      uri = URI.parse(raw)
      return fallback if uri.scheme.present? || uri.host.present?

      clean_path = uri.path.to_s
      return fallback unless clean_path.start_with?("/") && !clean_path.start_with?("//")

      uri.query.present? ? "#{clean_path}?#{uri.query}" : clean_path
    rescue URI::InvalidURIError
      fallback
    end

    private

    def verifier
      @verifier ||= begin
        secret = Rails.application.key_generator.generate_key("undo_action_v1", 32)
        ActiveSupport::MessageVerifier.new(secret, digest: "SHA256", serializer: JSON)
      end
    end

    def verify_token(token)
      verifier.verified(token, purpose: :undo_action)
    rescue StandardError
      nil
    end

    def consumed_cache_key(jti)
      "undo_action:consumed:#{jti}"
    end

    def token_consumed?(jti, consumed_jtis)
      Array(consumed_jtis).include?(jti) || Rails.cache.read(consumed_cache_key(jti)).present?
    end

    def mark_token_consumed!(jti)
      Rails.cache.write(consumed_cache_key(jti), true, expires_in: CONSUMED_CACHE_TTL)
    end

    def failure(message, return_to: nil)
      safe_ret = return_to.present? ? sanitize_return_path(return_to) : nil
      Result.new(success?: false, message: message, return_to: safe_ret, consumed_jti: nil)
    end

    def success(message, return_to: "/")
      Result.new(success?: true, message: message, return_to: sanitize_return_path(return_to), consumed_jti: nil)
    end

    def deep_stringify_primitives(value)
      case value
      when Hash
        value.each_with_object({}) { |(k, v), acc| acc[k.to_s] = deep_stringify_primitives(v) }
      when Array
        value.map { |v| deep_stringify_primitives(v) }
      when String, Integer, Float, TrueClass, FalseClass, NilClass
        value
      when Time, ActiveSupport::TimeWithZone
        value.iso8601(6)
      when Date
        value.iso8601
      when BigDecimal
        value.to_s("F")
      else
        value.to_s
      end
    end

    def execute_action(action, data, user, return_to)
      case action
      when "invoice_archive"
        undo_invoice_archive(data, user, return_to, target_archived: false)
      when "invoice_unarchive"
        undo_invoice_archive(data, user, return_to, target_archived: true)
      when "invoices_bulk_archive"
        undo_invoices_bulk_archive(data, user, return_to, target_archived: false)
      when "invoices_bulk_unarchive"
        undo_invoices_bulk_archive(data, user, return_to, target_archived: true)
      when "invoices_bulk_status"
        undo_invoices_bulk_status(data, user, return_to)
      when "tax_submission_update"
        undo_tax_submission_update(data, user, return_to, admin: false)
      when "tax_submissions_bulk_archive"
        undo_tax_submissions_bulk_archive(data, user, return_to, target_archived: false, admin: false)
      when "tax_submissions_bulk_unarchive"
        undo_tax_submissions_bulk_archive(data, user, return_to, target_archived: true, admin: false)
      when "admin_tax_submission_update"
        undo_tax_submission_update(data, user, return_to, admin: true)
      when "admin_tax_submissions_bulk_archive"
        undo_tax_submissions_bulk_archive(data, user, return_to, target_archived: false, admin: true)
      when "admin_tax_submissions_bulk_unarchive"
        undo_tax_submissions_bulk_archive(data, user, return_to, target_archived: true, admin: true)
      when "network_remove"
        undo_network_remove(data, user, return_to)
      when "network_add"
        undo_network_add(data, user, return_to)
      when "notification_mark_read"
        undo_notification_mark_read(data, user, return_to)
      when "notification_mark_unread"
        undo_notification_mark_unread(data, user, return_to)
      when "notifications_mark_all_read", "notifications_bulk_mark_read"
        undo_notifications_bulk_mark_read(data, user, return_to)
      when "notifications_bulk_mark_unread"
        undo_notifications_bulk_mark_unread(data, user, return_to)
      when "notification_destroy"
        undo_notification_destroy(data, user, return_to)
      when "notifications_bulk_destroy"
        undo_notifications_bulk_destroy(data, user, return_to)
      when "location_destroy"
        undo_location_destroy(data, user, return_to)
      when "locations_bulk_destroy"
        undo_locations_bulk_destroy(data, user, return_to)
      when "payment_destroy"
        undo_payment_destroy(data, user, return_to)
      else
        failure("Unsupported undo action.", return_to: return_to)
      end
    end

    # --- Invoice Handlers ---

    def undo_invoice_archive(data, user, return_to, target_archived:)
      invoice = user.invoices.find_by(id: data["id"].to_i)
      return failure("Invoice could not be found.", return_to: return_to) unless invoice
      return failure("Cannot modify an invoice with an associated credit note.", return_to: return_to) if invoice.has_associated_credit_note?

      if invoice.update(archived: target_archived)
        if target_archived
          ActivityLogger.log_archived(invoice, user)
          success("Undo complete: Invoice re-archived.", return_to: return_to)
        else
          ActivityLogger.log_unarchived(invoice, user)
          success("Undo complete: Invoice restored from archive.", return_to: return_to)
        end
      else
        failure("Unable to undo invoice archive change.", return_to: return_to)
      end
    end

    def undo_invoices_bulk_archive(data, user, return_to, target_archived:)
      ids = sanitize_id_array(data["ids"], limit: MAX_BULK_IDS)
      return failure("No invoices available to restore.", return_to: return_to) if ids.empty?

      restored = 0
      ActiveRecord::Base.transaction do
        user.invoices.where(id: ids).find_each do |inv|
          next if inv.has_associated_credit_note?
          next unless inv.update(archived: target_archived)

          restored += 1
          target_archived ? ActivityLogger.log_archived(inv, user) : ActivityLogger.log_unarchived(inv, user)
        end
      end

      return failure("No invoices could be restored.", return_to: return_to) if restored.zero?

      verb = target_archived ? "re-archived" : "restored from archive"
      success("Undo complete: #{restored} #{'invoice'.pluralize(restored)} #{verb}.", return_to: return_to)
    end

    def undo_invoices_bulk_status(data, user, return_to)
      entries = Array(data["entries"]).first(MAX_BULK_IDS)
      return failure("No invoices available to restore.", return_to: return_to) if entries.empty?

      previous_by_id = {}
      entries.each do |entry|
        next unless entry.is_a?(Array) && entry.size == 2

        inv_id = entry[0].to_i
        prev_status = entry[1].to_s
        next if inv_id <= 0 || !ALLOWED_INVOICE_STATUSES.include?(prev_status)

        previous_by_id[inv_id] = prev_status
      end

      return failure("No valid invoice status changes to undo.", return_to: return_to) if previous_by_id.empty?

      restored = 0
      ActiveRecord::Base.transaction do
        user.invoices.where(id: previous_by_id.keys).find_each do |inv|
          prev_status = previous_by_id[inv.id]
          current_status = inv.status
          next if current_status == prev_status
          next unless inv.update(status: prev_status)

          restored += 1
          ActivityLogger.log_invoice_status_changed(inv, user, current_status, prev_status)
        end
      end

      return failure("No invoice statuses could be restored.", return_to: return_to) if restored.zero?

      success("Undo complete: Restored status for #{restored} #{'invoice'.pluralize(restored)}.", return_to: return_to)
    end

    # --- Tax Submission Handlers ---

    def accessible_tax_submissions_for(user)
      my_company_ids = (user.companies.pluck(:id) << user.company_id).compact.uniq
      related_invoice_ids = Invoice.where(
        "user_id = ? OR recipient_company_id IN (?) OR sale_from_id IN (?)",
        user.id,
        my_company_ids,
        my_company_ids
      ).pluck(:id)

      TaxSubmission.where("company_id IN (?) OR invoice_id IN (?)", my_company_ids, related_invoice_ids)
    end

    def undo_tax_submission_update(data, user, return_to, admin:)
      if admin && user.role != "superadmin"
        return failure("Superadmin privileges required.", return_to: return_to)
      end

      scope = admin ? TaxSubmission.all : accessible_tax_submissions_for(user)
      submission = scope.find_by(id: data["id"].to_i)
      return failure("Tax submission could not be found.", return_to: return_to) unless submission

      previous = data["previous"]
      return failure("No previous submission state recorded.", return_to: return_to) unless previous.is_a?(Hash)

      attrs = {}
      ALLOWED_TAX_FIELDS.each do |field|
        next unless previous.key?(field)

        attrs[field.to_sym] = ActiveModel::Type::Boolean.new.cast(previous[field])
      end
      return failure("No valid fields to restore.", return_to: return_to) if attrs.empty?

      if submission.update(attrs)
        attrs.each do |field, val|
          ActivityLogger.log_tax_status_updated(submission, user, field.to_s, val)
        end
        success("Undo complete: Tax submission status restored.", return_to: return_to)
      else
        failure("Unable to restore tax submission status.", return_to: return_to)
      end
    end

    def undo_tax_submissions_bulk_archive(data, user, return_to, target_archived:, admin:)
      if admin && user.role != "superadmin"
        return failure("Superadmin privileges required.", return_to: return_to)
      end

      ids = sanitize_id_array(data["ids"], limit: MAX_BULK_IDS)
      return failure("No submissions available to restore.", return_to: return_to) if ids.empty?

      scope = admin ? TaxSubmission.all : accessible_tax_submissions_for(user)
      restored = 0
      ActiveRecord::Base.transaction do
        scope.where(id: ids).find_each do |sub|
          next unless sub.update(archived: target_archived)

          restored += 1
          ActivityLogger.log_tax_status_updated(sub, user, "archived", target_archived)
        end
      end

      return failure("No submissions could be restored.", return_to: return_to) if restored.zero?

      verb = target_archived ? "re-archived" : "restored from archive"
      success("Undo complete: #{restored} #{'submission'.pluralize(restored)} #{verb}.", return_to: return_to)
    end

    # --- Network Handlers ---

    def undo_network_remove(data, user, return_to)
      company = Company.find_by(id: data["company_id"].to_i)
      return failure("Company could not be found.", return_to: return_to) unless company
      return failure("This company is no longer active.", return_to: return_to) if company.tombstoned?

      own_company_ids = (user.company_ids + [user.company_id]).compact.uniq
      return failure("Cannot add your own company to your network.", return_to: return_to) if own_company_ids.include?(company.id)

      restored_status = data["previous_status"].to_s == "pending" ? "pending" : "approved"

      ActiveRecord::Base.transaction do
        network = user.networks.find_or_initialize_by(company: company)
        network.status = restored_status
        network.save!

        # Restore any reciprocal partner links that were disconnected alongside this removal,
        # strictly validating ownership so only the partner owner <-> user's own companies are restored.
        partner_owner = company.user
        if restored_status == "approved" && partner_owner.present? && partner_owner.id != user.id
          Array(data["reciprocals"]).each do |rec_data|
            next unless rec_data.is_a?(Hash)

            rec_user_id = rec_data["user_id"].to_i
            rec_company_id = rec_data["company_id"].to_i
            next unless rec_user_id == partner_owner.id && own_company_ids.include?(rec_company_id)

            rec_company = Company.active.find_by(id: rec_company_id)
            next unless rec_company

            rec_status = rec_data["previous_status"].to_s == "pending" ? "pending" : "approved"
            rec_network = partner_owner.networks.find_or_initialize_by(company: rec_company)
            rec_network.status = rec_status
            rec_network.save!
          end
        end
      end

      success("Undo complete: #{company.name} restored to your network.", return_to: return_to)
    end

    def undo_network_add(data, user, return_to)
      network = user.networks.includes(:company).find_by(company_id: data["company_id"].to_i)
      return failure("Company is no longer in your network.", return_to: return_to) unless network

      company_name = network.company&.name || "Company"
      was_pending = network.pending?
      network.destroy!
      msg = was_pending ? "Undo complete: partner request to #{company_name} canceled." : "Undo complete: #{company_name} removed from your network."
      success(msg, return_to: return_to)
    end

    # --- Notification Handlers ---

    def undo_notification_mark_read(data, user, return_to)
      notification = user.notifications.find_by(id: data["id"].to_i)
      return failure("Notification could not be found.", return_to: return_to) unless notification

      notification.update!(read_at: nil)
      success("Undo complete: Notification marked as unread.", return_to: return_to)
    end

    def undo_notification_mark_unread(data, user, return_to)
      notification = user.notifications.find_by(id: data["id"].to_i)
      return failure("Notification could not be found.", return_to: return_to) unless notification

      restored_time = parse_timestamp(data["read_at"]) || Time.current
      notification.update!(read_at: restored_time)
      success("Undo complete: Notification marked as read.", return_to: return_to)
    end

    def undo_notifications_bulk_mark_read(data, user, return_to)
      ids = sanitize_id_array(data["ids"], limit: MAX_BULK_IDS)
      return failure("No notifications available to restore.", return_to: return_to) if ids.empty?

      updated = user.notifications.where(id: ids).update_all(read_at: nil, updated_at: Time.current)
      user.reset_unread_notifications_count!
      return failure("No notifications could be restored.", return_to: return_to) if updated.zero?

      success("Undo complete: #{updated} #{'notification'.pluralize(updated)} marked as unread.", return_to: return_to)
    end

    def undo_notifications_bulk_mark_unread(data, user, return_to)
      entries = Array(data["entries"]).first(MAX_BULK_IDS)
      return failure("No notifications available to restore.", return_to: return_to) if entries.empty?

      restored = 0
      ActiveRecord::Base.transaction do
        entries.each do |entry|
          next unless entry.is_a?(Array) && entry.size == 2

          notif = user.notifications.find_by(id: entry[0].to_i)
          next unless notif

          restored_time = parse_timestamp(entry[1]) || Time.current
          notif.update_columns(read_at: restored_time, updated_at: Time.current)
          restored += 1
        end
      end
      user.reset_unread_notifications_count!

      return failure("No notifications could be restored.", return_to: return_to) if restored.zero?

      success("Undo complete: #{restored} #{'notification'.pluralize(restored)} marked as read.", return_to: return_to)
    end

    def undo_notification_destroy(data, user, return_to)
      snapshot = data["notification"]
      return failure("Notification snapshot is unavailable.", return_to: return_to) unless snapshot.is_a?(Hash)

      restored = restore_notification_from_snapshot(user, snapshot)
      return failure("Unable to restore notification.", return_to: return_to) unless restored

      success("Undo complete: Notification restored.", return_to: return_to)
    end

    def undo_notifications_bulk_destroy(data, user, return_to)
      snapshots = Array(data["notifications"]).first(MAX_NOTIFICATION_SNAPSHOTS)
      return failure("No notifications available to restore.", return_to: return_to) if snapshots.empty?

      restored = 0
      ActiveRecord::Base.transaction do
        snapshots.each do |snapshot|
          next unless snapshot.is_a?(Hash)

          restored += 1 if restore_notification_from_snapshot(user, snapshot)
        end
      end

      return failure("No notifications could be restored.", return_to: return_to) if restored.zero?

      success("Undo complete: #{restored} #{'notification'.pluralize(restored)} restored.", return_to: return_to)
    end

    def restore_notification_from_snapshot(user, snapshot)
      category = snapshot["category"].to_s
      return nil unless Notification.categories.key?(category)

      action = snapshot["action"].to_s.presence
      title = snapshot["title"].to_s.presence
      return nil unless action && title

      actor_id = snapshot["actor_id"].to_i
      valid_actor_id = actor_id > 0 && User.exists?(id: actor_id) ? actor_id : nil

      notifiable_type = snapshot["notifiable_type"].to_s
      notifiable_id = snapshot["notifiable_id"].to_i
      unless ALLOWED_NOTIFIABLE_TYPES.include?(notifiable_type) && notifiable_id > 0
        notifiable_type = nil
        notifiable_id = nil
      end

      target_url = snapshot["target_url"].presence
      target_url = sanitize_return_path(target_url, fallback: "/notifications") if target_url

      notification = user.notifications.build(
        actor_id: valid_actor_id,
        notifiable_type: notifiable_type,
        notifiable_id: notifiable_id,
        category: category,
        action: action,
        title: title,
        message: snapshot["message"],
        target_url: target_url,
        read_at: parse_timestamp(snapshot["read_at"]),
        created_at: parse_timestamp(snapshot["created_at"]) || Time.current
      )
      notification.skip_creation_toast = true
      notification.save ? notification : nil
    end

    # --- Location Handlers ---

    def undo_location_destroy(data, user, return_to)
      snapshot = data["location"]
      return failure("Location snapshot is unavailable.", return_to: return_to) unless snapshot.is_a?(Hash)

      location = nil
      ActiveRecord::Base.transaction do
        location = restore_location_from_snapshot(user, snapshot)
        raise ActiveRecord::Rollback unless location
      end

      return failure("Unable to restore location.", return_to: return_to) unless location

      label = location.location_name.presence || "Location"
      success("Undo complete: #{label} restored.", return_to: return_to)
    end

    def undo_locations_bulk_destroy(data, user, return_to)
      snapshots = Array(data["locations"]).first(MAX_LOCATION_SNAPSHOTS)
      return failure("No locations available to restore.", return_to: return_to) if snapshots.empty?

      restored = 0
      ActiveRecord::Base.transaction do
        snapshots.each do |snapshot|
          next unless snapshot.is_a?(Hash)

          restored += 1 if restore_location_from_snapshot(user, snapshot)
        end
      end

      return failure("No locations could be restored.", return_to: return_to) if restored.zero?

      success("Undo complete: #{restored} #{'location'.pluralize(restored)} restored.", return_to: return_to)
    end

    def restore_location_from_snapshot(user, snapshot)
      attrs = {}
      ALLOWED_LOCATION_ATTRS.each do |attr|
        attrs[attr.to_sym] = snapshot[attr] if snapshot.key?(attr)
      end

      location = user.locations.build(attrs)
      return nil unless location.save

      relink_location_invoices(user, location, snapshot["links"]) if snapshot["links"].is_a?(Hash)
      location
    end

    def relink_location_invoices(user, location, links)
      ship_ids = sanitize_id_array(links["ship_from"], limit: MAX_BULK_IDS)
      remit_ids = sanitize_id_array(links["remit_to"], limit: MAX_BULK_IDS)
      tax_rep_ids = sanitize_id_array(links["tax_rep"], limit: MAX_BULK_IDS)

      if ship_ids.any?
        user.invoices.where(id: ship_ids, ship_from_location_id: nil).update_all(ship_from_location_id: location.id)
      end
      if remit_ids.any?
        user.invoices.where(id: remit_ids, remit_to_location_id: nil).update_all(remit_to_location_id: location.id)
      end
      if tax_rep_ids.any?
        user.invoices.where(id: tax_rep_ids, tax_representative_location_id: nil).update_all(tax_representative_location_id: location.id)
      end
    end

    # --- Payment Handler ---

    def undo_payment_destroy(data, user, return_to)
      invoice = user.invoices.find_by(id: data["invoice_id"].to_i)
      return failure("Invoice could not be found.", return_to: return_to) unless invoice
      return failure("Cannot restore payment for this invoice.", return_to: return_to) if invoice.invoice_type != "sale" || invoice.has_associated_credit_note? || invoice.status == "draft" || invoice.quote?

      payment_data = data["payment"]
      return failure("Payment details are unavailable.", return_to: return_to) unless payment_data.is_a?(Hash)

      payment_date = Date.iso8601(payment_data["payment_date"].to_s) rescue nil
      return failure("Payment date is invalid.", return_to: return_to) unless payment_date

      payment = invoice.payments.build(
        payment_method: payment_data["payment_method"],
        reference_number: payment_data["reference_number"],
        payment_date: payment_date,
        amount: payment_data["amount"],
        notes: payment_data["notes"]
      )
      payment.user = user

      restored = false
      ActiveRecord::Base.transaction do
        unless payment.save
          raise ActiveRecord::Rollback
        end

        new_total_paid = invoice.payments.sum(:amount).to_f
        is_fully_paid = (new_total_paid >= invoice.grand_total - 0.001)
        new_status = is_fully_paid ? "paid" : "partially_paid"
        invoice.update!(status: new_status)

        sale_company_id = invoice.user.company&.id || invoice.user.companies.first&.id
        purchase_invoice = Invoice.find_by(
          invoice_number: invoice.invoice_number,
          invoice_type: "purchase",
          invoice_category: invoice.invoice_category,
          sale_from_id: sale_company_id,
          recipient_company_id: invoice.recipient_company_id
        )
        if purchase_invoice
          purchase_invoice.update!(status: new_status)
          counter_payment = purchase_invoice.payments.build(
            payment_method: payment.payment_method,
            reference_number: payment.reference_number,
            payment_date: payment.payment_date,
            amount: payment.amount,
            notes: payment.notes
          )
          counter_payment.user = purchase_invoice.user
          counter_payment.save(validate: false)
          ActivityLogger.log_invoice_payment_recorded(purchase_invoice, user, payment)
        end

        ActivityLogger.log_invoice_payment_recorded(invoice, user, payment)
        restored = true
      end

      return failure("Unable to restore payment receipt.", return_to: return_to) unless restored

      success("Undo complete: Payment receipt of #{payment.formatted_amount} restored.", return_to: return_to)
    end

    def sanitize_id_array(raw_ids, limit:)
      Array(raw_ids).first(limit).map(&:to_i).select { |id| id > 0 }.uniq
    end

    def parse_timestamp(value)
      return nil if value.blank?

      Time.iso8601(value.to_s)
    rescue ArgumentError
      nil
    end
  end
end
