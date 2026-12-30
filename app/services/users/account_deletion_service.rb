# frozen_string_literal: true

module Users
  # Handles pre-deletion obligation checks, shared financial/tax ledger protection,
  # counterparty company tombstoning/anonymization, and safe account deletion.
  class AccountDeletionService
    ANONYMIZED_EMAIL = "deleted-account@anonymized.invalid"
    ANONYMIZED_USER_NAME = "Deleted User"

    OPEN_INVOICE_STATUSES = %w[sent pending approved partially_paid].freeze
    SETTLEABLE_INVOICE_CATEGORIES = %w[standard].freeze

    class ActiveObligationsError < StandardError
      attr_reader :obligations

      def initialize(obligations, message = nil)
        @obligations = obligations
        super(message || obligations.blocking_alert_message)
      end
    end

    ObligationItem = Struct.new(:key, :label, :count, :description, :action_label, :route_key, keyword_init: true)

    ObligationsSummary = Struct.new(
      :sole_superadmin,
      :active_subscriptions_count,
      :unsettled_invoices_count,
      :pending_tax_submissions_count,
      :counterparty_invoices_count,
      :counterparty_payments_count,
      :counterparty_subscriptions_count,
      :counterparty_tax_submissions_count,
      :tombstoned_companies_count,
      keyword_init: true
    ) do
      def sole_superadmin?
        sole_superadmin == true
      end

      def blocking?
        sole_superadmin? ||
          active_subscriptions_count.to_i.positive? ||
          unsettled_invoices_count.to_i.positive? ||
          pending_tax_submissions_count.to_i.positive?
      end

      def shared_records_present?
        total_shared_records_count.positive? || tombstoned_companies_count.to_i.positive?
      end

      def total_shared_records_count
        counterparty_invoices_count.to_i +
          counterparty_payments_count.to_i +
          counterparty_subscriptions_count.to_i +
          counterparty_tax_submissions_count.to_i
      end

      def blocking_items
        items = []

        if sole_superadmin?
          items << ObligationItem.new(
            key: :sole_superadmin,
            label: "Sole superadmin account",
            count: nil,
            description: "Assign superadmin access to another user before deleting this account so admin tax review workflows remain accessible.",
            action_label: nil,
            route_key: nil
          )
        end

        if active_subscriptions_count.to_i.positive?
          items << ObligationItem.new(
            key: :active_subscriptions,
            label: active_subscriptions_count.to_i == 1 ? "Active subscription" : "Active subscriptions",
            count: active_subscriptions_count.to_i,
            description: "Cancel or complete active recurring billing contracts before closing your account.",
            action_label: "Manage subscriptions",
            route_key: :subscriptions
          )
        end

        if unsettled_invoices_count.to_i.positive?
          items << ObligationItem.new(
            key: :unsettled_invoices,
            label: unsettled_invoices_count.to_i == 1 ? "Unsettled invoice" : "Unsettled invoices",
            count: unsettled_invoices_count.to_i,
            description: "Settle, mark paid, reject, or archive open sent/approved/partially paid invoices.",
            action_label: "Review invoices",
            route_key: :invoices
          )
        end

        if pending_tax_submissions_count.to_i.positive?
          items << ObligationItem.new(
            key: :pending_tax_submissions,
            label: pending_tax_submissions_count.to_i == 1 ? "Pending tax submission" : "Pending tax submissions",
            count: pending_tax_submissions_count.to_i,
            description: "Process or archive pending tax document submissions before closing your account.",
            action_label: "Review tax submissions",
            route_key: :tax_submissions
          )
        end

        items
      end

      def financial_summary_sentence
        parts = []
        parts << "#{active_subscriptions_count} active #{active_subscriptions_count == 1 ? 'subscription' : 'subscriptions'}" if active_subscriptions_count.to_i.positive?
        parts << "#{unsettled_invoices_count} unsettled #{unsettled_invoices_count == 1 ? 'invoice' : 'invoices'}" if unsettled_invoices_count.to_i.positive?
        parts << "#{pending_tax_submissions_count} pending tax #{pending_tax_submissions_count == 1 ? 'submission' : 'submissions'}" if pending_tax_submissions_count.to_i.positive?
        parts.to_sentence
      end

      def blocking_summary_sentence
        parts = []
        parts << "sole superadmin role" if sole_superadmin?
        financial = financial_summary_sentence
        parts << financial if financial.present?
        parts.to_sentence
      end

      def blocking_alert_message
        financial = financial_summary_sentence
        if sole_superadmin? && financial.present?
          "Cannot delete the sole superadmin account, and you still have #{financial}. Assign another superadmin and resolve active obligations first."
        elsif sole_superadmin?
          "Cannot delete the sole superadmin account. Assign another superadmin before closing this account."
        else
          "Cannot delete account while you have #{financial}. Please resolve them first."
        end
      end
    end

    def initialize(user)
      @user = user
    end

    # Computes blocking active obligations and non-blocking counterparty ledger records
    # that will be preserved & anonymized rather than hard-deleted.
    def obligations
      owned_company_ids = owned_company_ids_for_user

      sole_superadmin = @user.sole_superadmin?
      active_subscriptions_count = count_active_subscriptions(owned_company_ids)
      unsettled_invoices_count = count_unsettled_invoices(owned_company_ids)
      pending_tax_submissions_count = count_pending_tax_submissions(owned_company_ids)

      shared = compute_shared_records_summary(owned_company_ids)

      ObligationsSummary.new(
        sole_superadmin: sole_superadmin,
        active_subscriptions_count: active_subscriptions_count,
        unsettled_invoices_count: unsettled_invoices_count,
        pending_tax_submissions_count: pending_tax_submissions_count,
        counterparty_invoices_count: shared[:invoices_count],
        counterparty_payments_count: shared[:payments_count],
        counterparty_subscriptions_count: shared[:subscriptions_count],
        counterparty_tax_submissions_count: shared[:tax_submissions_count],
        tombstoned_companies_count: shared[:tombstoned_companies_count]
      )
    end

    # Permanently removes the user account and private/unreferenced data while
    # preserving and anonymizing shared counterparty financial & tax records.
    def delete!
      ActiveRecord::Base.transaction do
        # Lock all superadmin rows in deterministic order when deleting a superadmin
        # so two concurrent superadmin deletions cannot leave zero superadmins.
        if @user.superadmin?
          User.where(role: "superadmin").order(:id).lock.load
        end
        @user.lock!

        current_obligations = obligations
        raise ActiveObligationsError.new(current_obligations) if current_obligations.blocking?

        # Invalidate authentication & verification tokens first
        @user.update_columns(
          company_id: nil,
          account_deletion_token_digest: nil,
          account_deletion_sent_at: nil,
          reset_password_token: nil,
          reset_password_sent_at: nil,
          remember_created_at: nil
        )

        owned_company_ids = owned_company_ids_for_user
        own_invoice_ids = Invoice.where(user_id: @user.id).pluck(:id)

        retained_own_invoice_ids = find_retained_own_invoice_ids(own_invoice_ids, owned_company_ids)
        deletable_own_invoice_ids = own_invoice_ids - retained_own_invoice_ids

        # 1. Preserve user's own invoices that back counterparty tax submissions or references,
        # keeping historical invoice/delivery details intact while detaching deleted user/location FKs.
        if retained_own_invoice_ids.any?
          Invoice.where(id: retained_own_invoice_ids).update_all(
            user_id: nil,
            subscription_id: nil,
            ship_from_location_id: nil,
            remit_to_location_id: nil,
            tax_representative_location_id: nil,
            updated_at: Time.current
          )

          # Preserve payments attached to retained invoices by nullifying user_id
          Payment.where(invoice_id: retained_own_invoice_ids, user_id: @user.id).update_all(
            user_id: nil,
            updated_at: Time.current
          )
        end

        # 2. Payments: delete ONLY payments belonging to deletable own invoices;
        # decouple user_id on any remaining payments belonging to counterparty/retained invoices.
        if deletable_own_invoice_ids.any?
          Payment.where(invoice_id: deletable_own_invoice_ids).delete_all
        end
        Payment.where(user_id: @user.id).update_all(user_id: nil, updated_at: Time.current)

        # 3. Legacy credit_notes table: delete only rows tied to deletable own invoices;
        # decouple user references on any surviving counterparty/retained rows (parameterized SQL).
        cleanup_legacy_credit_notes!(deletable_own_invoice_ids)

        # 3b. Invoice conversation messages: re-home messages from deletable invoices that have
        # a surviving counterparty invoice so partner threads stay intact with original details,
        # and delete purely private messages on deletable invoices without a counterpart.
        preserve_invoice_messages!(deletable_own_invoice_ids, owned_company_ids)

        # 4. Notifications & Activities (detach deleted user FK, preserve historical audit details)
        Notification.where(actor_id: @user.id).update_all(actor_id: nil)
        Notification.where(recipient_id: @user.id).delete_all

        Activity.where(user_id: @user.id).update_all(user_id: nil)
        if deletable_own_invoice_ids.any?
          Activity.where(trackable_type: "Invoice", trackable_id: deletable_own_invoice_ids).delete_all
        end

        # 5. Tax submissions: destroy ONLY purely self-owned submissions on deletable own invoices.
        # NEVER destroy or overwrite counterparty tax submissions or submissions filed to counterparties.
        if deletable_own_invoice_ids.any?
          self_owned_submissions = TaxSubmission.where(invoice_id: deletable_own_invoice_ids)
          self_owned_submissions = if owned_company_ids.any?
                                     self_owned_submissions.where(company_id: owned_company_ids)
                                   else
                                     self_owned_submissions.none
                                   end
          self_owned_submissions.find_each(&:destroy!)
        end

        # 6. Destroy ONLY deletable own invoices (never touch counterparty invoices!)
        if deletable_own_invoice_ids.any?
          Invoice.where(credit_note_original_invoice_id: deletable_own_invoice_ids).update_all(credit_note_original_invoice_id: nil)
          Invoice.where(recurring_parent_invoice_id: deletable_own_invoice_ids).update_all(recurring_parent_invoice_id: nil)
          Invoice.where(id: deletable_own_invoice_ids).update_all(
            credit_note_original_invoice_id: nil,
            recurring_parent_invoice_id: nil,
            subscription_id: nil
          )
          Invoice.where(id: deletable_own_invoice_ids).find_each(&:destroy!)
        end

        # 7. Subscriptions: delete ONLY subscriptions owned by this user.
        # NEVER delete counterparty subscriptions referencing this user's companies!
        own_subscription_ids = Subscription.where(user_id: @user.id).pluck(:id)
        if own_subscription_ids.any?
          Invoice.where(subscription_id: own_subscription_ids).update_all(subscription_id: nil)
          Subscription.where(id: own_subscription_ids).delete_all
        end

        # 8. Companies: deactivate (soft-delete) any owned company still referenced by surviving
        # counterparty/retained invoices, subscriptions, or tax submissions while keeping its
        # real details intact for historical documents; hard-delete unreferenced ones.
        handle_owned_companies!(owned_company_ids)

        # 9. Remaining personal records
        InvoiceConversationParticipant.where(user_id: @user.id).delete_all
        InvoiceConversationParticipant.where(added_by_id: @user.id).update_all(added_by_id: nil)
        CompanyAnnouncementRead.where(user_id: @user.id).delete_all
        CompanyAnnouncement.where(author_id: @user.id).update_all(
          author_id: nil,
          updated_at: Time.current
        )
        CompanyMembership.where(user_id: @user.id).delete_all
        CompanyMembership.where(invited_by_id: @user.id).update_all(invited_by_id: nil)
        CompanyInvitation.where(invited_by_id: @user.id).update_all(invited_by_id: nil)
        CompanyInvitation.where(accepted_by_id: @user.id).update_all(accepted_by_id: nil)
        if @user.email.present?
          CompanyInvitation.where(email: @user.email.to_s.strip.downcase, status: "pending").delete_all
        end
        Network.where(user_id: @user.id).delete_all
        Recommendation.where(user_id: @user.id).delete_all

        owned_location_ids = Location.where(user_id: @user.id).pluck(:id)
        if owned_location_ids.any?
          Invoice.where(ship_from_location_id: owned_location_ids).update_all(ship_from_location_id: nil)
          Invoice.where(remit_to_location_id: owned_location_ids).update_all(remit_to_location_id: nil)
          Invoice.where(tax_representative_location_id: owned_location_ids).update_all(tax_representative_location_id: nil)
          Location.where(id: owned_location_ids).find_each(&:destroy!)
        end

        @user.profile_image.purge if @user.profile_image.attached?
        @user.destroy!
      end
    end

    private

    def owned_company_ids_for_user
      Company.where(user_id: @user.id).pluck(:id)
    end

    def count_active_subscriptions(owned_company_ids)
      # 1. Explicit Subscription model records in active state
      sub_scope = Subscription.where(status: "active")
      active_sub_records = if owned_company_ids.any?
                             sub_scope.where(
                               "user_id = :uid OR recipient_company_id IN (:cids) OR sale_from_company_id IN (:cids)",
                               uid: @user.id,
                               cids: owned_company_ids
                             ).count
                           else
                             sub_scope.where(user_id: @user.id).count
                           end

      # 2. Active recurring parent Invoice contracts (deduplicated across mirrored sale/purchase copies)
      parent_scope = Invoice.where(recurring_parent_invoice_id: nil, archived: [false, nil])
                            .includes(:recurring_sub_invoices, :recipient_company, :sale_from)
      parent_scope = if owned_company_ids.any?
                       parent_scope.where(
                         "user_id = :uid OR recipient_company_id IN (:cids) OR sale_from_id IN (:cids)",
                         uid: @user.id,
                         cids: owned_company_ids
                       )
                     else
                       parent_scope.where(user_id: @user.id)
                     end

      active_contracts = parent_scope.select(&:subscription_active?)
      unique_contract_keys = active_contracts.map do |inv|
        [inv.invoice_number.presence || inv.id, inv.sale_from_id, inv.recipient_company_id]
      end.uniq

      active_sub_records + unique_contract_keys.size
    end

    def count_unsettled_invoices(_owned_company_ids)
      # Only count open, unarchived standard invoices belonging to this user that they can
      # actually view and resolve on /invoices. Counterparty mirrored copies (which the user
      # cannot view, archive, or settle) are preserved & anonymized separately on deletion.
      candidates = Invoice.where(
        user_id: @user.id,
        status: OPEN_INVOICE_STATUSES,
        invoice_category: SETTLEABLE_INVOICE_CATEGORIES,
        archived: [false, nil]
      ).select(:id, :invoice_number, :invoice_type, :sale_from_id, :recipient_company_id, :total).to_a

      return 0 if candidates.empty?

      # Exclude standard invoices offset by an associated credit note (app forbids settling/archiving them)
      credit_note_rows = Invoice.where(
        user_id: @user.id,
        invoice_category: "credit_note"
      ).pluck(:credit_note_original_invoice_id, :invoice_number, :invoice_type, :sale_from_id)

      credited_original_ids = {}
      credited_tuples = {}
      credit_note_rows.each do |orig_id, inv_num, inv_type, sf_id|
        credited_original_ids[orig_id] = true if orig_id.present?
        credited_tuples[[inv_num, inv_type, sf_id]] = true if inv_num.present?
      end

      candidates.reject! do |inv|
        credited_original_ids[inv.id] ||
          (inv.invoice_number.present? && credited_tuples[[inv.invoice_number, inv.invoice_type, inv.sale_from_id]])
      end

      return 0 if candidates.empty?

      # Exclude invoices whose recorded payments already cover 100% of a positive grand_total
      paid_by_invoice_id = Payment.where(invoice_id: candidates.map(&:id)).group(:invoice_id).sum(:amount)
      candidates.reject! do |inv|
        gt = inv.grand_total.to_f
        gt.positive? && paid_by_invoice_id[inv.id].to_f >= gt
      end

      candidates.size
    end

    def count_pending_tax_submissions(owned_company_ids)
      base = TaxSubmission.joins(:invoice)
                          .where(archived: [false, nil])
                          .where(processed: [false, nil])

      # Incoming or outgoing pending submissions tied to non-draft invoices or involving a counterparty
      scope = if owned_company_ids.any?
                base.where(
                  "(tax_submissions.company_id IN (:cids) AND (invoices.user_id IS NULL OR invoices.user_id != :uid OR invoices.status != 'draft')) OR " \
                  "(invoices.user_id = :uid AND (tax_submissions.company_id NOT IN (:cids) OR invoices.status != 'draft'))",
                  cids: owned_company_ids,
                  uid: @user.id
                )
              else
                base.where("invoices.user_id = :uid", uid: @user.id)
              end

      scope.distinct.count
    end

    def find_retained_own_invoice_ids(own_invoice_ids, owned_company_ids)
      return [] if own_invoice_ids.empty?

      retained = []

      # Own invoices that back a counterparty's incoming TaxSubmission
      ts_scope = TaxSubmission.where(invoice_id: own_invoice_ids)
      ts_scope = ts_scope.where.not(company_id: owned_company_ids) if owned_company_ids.any?
      retained |= ts_scope.distinct.pluck(:invoice_id)

      # Own invoices referenced as parent/original by another user's (or previously anonymized) invoice
      retained |= Invoice.where("user_id IS NULL OR user_id != ?", @user.id)
                         .where(credit_note_original_invoice_id: own_invoice_ids)
                         .distinct
                         .pluck(:credit_note_original_invoice_id)
      retained |= Invoice.where("user_id IS NULL OR user_id != ?", @user.id)
                         .where(recurring_parent_invoice_id: own_invoice_ids)
                         .distinct
                         .pluck(:recurring_parent_invoice_id)

      retained.compact.uniq
    end

    def compute_shared_records_summary(owned_company_ids)
      own_invoice_ids = Invoice.where(user_id: @user.id).pluck(:id)
      retained_own_invoice_ids = find_retained_own_invoice_ids(own_invoice_ids, owned_company_ids)

      counterparty_invoice_ids = if owned_company_ids.any?
                                   Invoice.where("user_id IS NULL OR user_id != ?", @user.id)
                                          .where(
                                            "recipient_company_id IN (:cids) OR sale_from_id IN (:cids)",
                                            cids: owned_company_ids
                                          )
                                          .pluck(:id)
                                 else
                                   []
                                 end

      preserved_invoice_ids = (counterparty_invoice_ids | retained_own_invoice_ids).uniq

      payments_count = preserved_invoice_ids.any? ? Payment.where(invoice_id: preserved_invoice_ids).count : 0

      subscriptions_count = if owned_company_ids.any?
                              Subscription.where.not(user_id: @user.id)
                                          .where(
                                            "recipient_company_id IN (:cids) OR sale_from_company_id IN (:cids)",
                                            cids: owned_company_ids
                                          )
                                          .count
                            else
                              0
                            end

      tax_submission_ids = []
      if owned_company_ids.any?
        tax_submission_ids |= TaxSubmission.joins(:invoice)
                                           .where(company_id: owned_company_ids)
                                           .where("invoices.user_id IS NULL OR invoices.user_id != ?", @user.id)
                                           .pluck(:id)
      end
      if retained_own_invoice_ids.any?
        ts_on_retained = TaxSubmission.where(invoice_id: retained_own_invoice_ids)
        ts_on_retained = ts_on_retained.where.not(company_id: owned_company_ids) if owned_company_ids.any?
        tax_submission_ids |= ts_on_retained.pluck(:id)
      end
      tax_submission_ids = tax_submission_ids.uniq

      tombstoned_company_ids = []
      if owned_company_ids.any?
        if preserved_invoice_ids.any?
          tombstoned_company_ids |= Invoice.where(id: preserved_invoice_ids, recipient_company_id: owned_company_ids)
                                           .distinct.pluck(:recipient_company_id)
          tombstoned_company_ids |= Invoice.where(id: preserved_invoice_ids, sale_from_id: owned_company_ids)
                                           .distinct.pluck(:sale_from_id)
        end
        tombstoned_company_ids |= Subscription.where.not(user_id: @user.id)
                                              .where(recipient_company_id: owned_company_ids)
                                              .distinct.pluck(:recipient_company_id)
        tombstoned_company_ids |= Subscription.where.not(user_id: @user.id)
                                              .where(sale_from_company_id: owned_company_ids)
                                              .distinct.pluck(:sale_from_company_id)
        if tax_submission_ids.any?
          tombstoned_company_ids |= TaxSubmission.where(id: tax_submission_ids, company_id: owned_company_ids)
                                                 .distinct.pluck(:company_id)
        end
      end

      {
        invoices_count: preserved_invoice_ids.size,
        payments_count: payments_count,
        subscriptions_count: subscriptions_count,
        tax_submissions_count: tax_submission_ids.size,
        tombstoned_companies_count: tombstoned_company_ids.compact.uniq.size
      }
    end

    def cleanup_legacy_credit_notes!(deletable_own_invoice_ids)
      conn = ActiveRecord::Base.connection
      return unless conn.table_exists?(:credit_notes)

      if deletable_own_invoice_ids.any?
        conn.delete(
          ActiveRecord::Base.sanitize_sql_array([
            "DELETE FROM credit_notes WHERE invoice_id IN (?)",
            deletable_own_invoice_ids
          ])
        )
      end

      conn.update(
        ActiveRecord::Base.sanitize_sql_array([
          "UPDATE credit_notes SET user_id = NULL WHERE user_id = ?",
          @user.id
        ])
      )
      conn.update(
        ActiveRecord::Base.sanitize_sql_array([
          "UPDATE credit_notes SET created_by_user_id = NULL WHERE created_by_user_id = ?",
          @user.id
        ])
      )
    end

    def preserve_invoice_messages!(deletable_own_invoice_ids, owned_company_ids)
      now = Time.current

      if deletable_own_invoice_ids.any?
        invoice_ids_with_messages = InvoiceMessage.where(invoice_id: deletable_own_invoice_ids).distinct.pluck(:invoice_id)

        if invoice_ids_with_messages.any?
          Invoice.where(id: invoice_ids_with_messages).find_each do |inv|
            counterpart = inv.counterpart_invoice
            if counterpart.nil? && inv.sale? && owned_company_ids.any? && inv.invoice_number.present? && inv.recipient_company_id.present?
              counterpart = Invoice.where(
                invoice_type: "purchase",
                invoice_category: inv.invoice_category,
                invoice_number: inv.invoice_number,
                recipient_company_id: inv.recipient_company_id,
                sale_from_id: owned_company_ids
              ).where.not(id: deletable_own_invoice_ids).order(id: :desc).first
            end

            if counterpart && !deletable_own_invoice_ids.include?(counterpart.id)
              InvoiceMessage.where(invoice_id: inv.id).update_all(
                invoice_id: counterpart.id,
                updated_at: now
              )
            end
          end
        end

        InvoiceMessage.where(invoice_id: deletable_own_invoice_ids).find_each do |msg|
          msg.attachments.purge if msg.attachments.attached?
          msg.destroy!
        end
      end

      InvoiceMessage.where(user_id: @user.id).update_all(
        user_id: nil,
        updated_at: now
      )
    end

    def handle_owned_companies!(owned_company_ids)
      return if owned_company_ids.empty?

      now = Time.current
      transferred_company_ids = []

      # If an owned company has other active team members, transfer ownership to the
      # highest-ranked surviving member so the company remains active and able to
      # send and receive invoices without broken/tombstoned recipient references.
      Company.active.where(id: owned_company_ids).find_each do |company|
        successor_membership = company.company_memberships
                                      .joins(:user)
                                      .includes(:user)
                                      .where.not(user_id: @user.id)
                                      .ordered_for_roster
                                      .first
        next unless successor_membership&.user

        transferred_company_ids << company.id
        successor_user = successor_membership.user
        successor_membership.update_columns(role: "owner", updated_at: now)
        company.update_columns(user_id: successor_user.id, updated_at: now)
        if successor_user.company_id.nil?
          successor_user.update_columns(company_id: company.id, updated_at: now)
        end
      end

      remaining_company_ids = owned_company_ids - transferred_company_ids
      return if remaining_company_ids.empty?

      tombstone_company_ids = []
      tombstone_company_ids |= Invoice.where(recipient_company_id: remaining_company_ids).distinct.pluck(:recipient_company_id)
      tombstone_company_ids |= Invoice.where(sale_from_id: remaining_company_ids).distinct.pluck(:sale_from_id)
      tombstone_company_ids |= Subscription.where(recipient_company_id: remaining_company_ids).distinct.pluck(:recipient_company_id)
      tombstone_company_ids |= Subscription.where(sale_from_company_id: remaining_company_ids).distinct.pluck(:sale_from_company_id)
      tombstone_company_ids |= TaxSubmission.where(company_id: remaining_company_ids).distinct.pluck(:company_id)
      tombstone_company_ids = tombstone_company_ids.compact.uniq

      deletable_company_ids = remaining_company_ids - tombstone_company_ids

      if tombstone_company_ids.any?
        Company.where(id: tombstone_company_ids).find_each(&:deactivate_for_account_deletion!)
      end

      if deletable_company_ids.any?
        User.where(company_id: deletable_company_ids).update_all(company_id: nil)
        InvoiceConversationParticipant.where(company_id: deletable_company_ids).delete_all
        CompanyAnnouncement.where(company_id: deletable_company_ids).delete_all
        CompanyInvitation.where(company_id: deletable_company_ids).delete_all
        CompanyMembership.where(company_id: deletable_company_ids).delete_all
        Activity.where(company_id: deletable_company_ids).update_all(company_id: nil)
        TaxRate.where(company_id: deletable_company_ids).delete_all
        Unit.where(company_id: deletable_company_ids).delete_all
        Network.where(company_id: deletable_company_ids).delete_all
        Recommendation.where(company_id: deletable_company_ids).delete_all
        Company.where(id: deletable_company_ids).find_each do |company|
          company.profile_image.purge if company.profile_image.attached?
          company.destroy!
        end
      end
    end
  end
end
