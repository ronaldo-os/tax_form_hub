class NotificationService
  class << self
    def notify(recipient:, actor: nil, notifiable: nil, category: "invoices", action:, title:, message: nil, target_url: nil)
      return unless recipient

      # Avoid notifying oneself unless explicit system action
      return if actor && actor.id == recipient.id

      Notification.create!(
        recipient: recipient,
        actor: actor,
        notifiable: notifiable,
        category: category,
        action: action,
        title: title,
        message: message,
        target_url: target_url
      )
    rescue StandardError => e
      Rails.logger.error "[NotificationService] Failed to create notification: #{e.message}\n#{e.backtrace.first(3).join("\n")}"
      nil
    end

    def resolve_invoice_for_recipient(invoice, recipient_user)
      return invoice if invoice.blank? || recipient_user.blank?
      return invoice if invoice.user_id == recipient_user.id

      # If invoice does not belong to recipient_user, look up recipient_user's counterpart version
      target_type = (invoice.invoice_type == "sale" ? "purchase" : "sale")
      recipient_user.invoices.find_by(
        invoice_number: invoice.invoice_number,
        invoice_type: target_type
      ) || recipient_user.invoices.find_by(invoice_number: invoice.invoice_number) || invoice
    end

    def notify_tax_submitted(tax_submission, actor = nil)
      invoice = tax_submission.invoice
      return unless invoice

      # 1. Notify the invoice sender/seller
      recipient_user = invoice.sender_user || invoice.user
      sender_name = actor&.company&.name || actor&.email || tax_submission.email || "A customer"

      if recipient_user
        notify(
          recipient: recipient_user,
          actor: actor,
          notifiable: tax_submission,
          category: :taxes,
          action: "tax_submitted",
          title: "BIR Form 2307 Submitted",
          message: "#{sender_name} submitted tax documents for Invoice ##{invoice.invoice_number}.",
          target_url: "/tax_submissions"
        )
      end

      # 2. Notify all Superadmins
      superadmins = User.where(role: "superadmin")
      superadmins = superadmins.where.not(id: actor.id) if actor

      superadmins.find_each do |admin|
        notify(
          recipient: admin,
          actor: actor,
          notifiable: tax_submission,
          category: :taxes,
          action: "tax_submitted_admin",
          title: "New Tax Submission",
          message: "Tax documents submitted for Invoice ##{invoice.invoice_number} by #{sender_name}.",
          target_url: "/admin/tax_submissions"
        )
      end
    end

    def notify_tax_status_updated(tax_submission, status_message, actor = nil)
      submitter = User.find_by(email: tax_submission.email)
      return unless submitter

      invoice_num = tax_submission.invoice&.invoice_number || "tax filing"
      title = if tax_submission.reviewed? && tax_submission.processed?
                "Tax Submission Approved & Processed"
              elsif tax_submission.reviewed?
                "Tax Submission Reviewed"
              elsif tax_submission.processed?
                "Tax Submission Processed"
              else
                "Tax Submission Updated"
              end

      notify(
        recipient: submitter,
        actor: actor,
        notifiable: tax_submission,
        category: :taxes,
        action: "tax_status_updated",
        title: title,
        message: status_message.presence || "Your tax submission for Invoice ##{invoice_num} has been updated.",
        target_url: "/tax_submissions/home"
      )
    end

    def notify_network_request_received(network)
      recipient_user = network.company&.user
      return unless recipient_user

      notify(
        recipient: recipient_user,
        actor: network.user,
        notifiable: network,
        category: :system,
        action: "network_request_received",
        title: "New Partner Request",
        message: "#{network.requester_display_name} requested to connect with #{network.company.name}.",
        target_url: "/networks"
      )
    end

    def notify_network_request_decision(network, decision:)
      recipient_user = network.user
      return unless recipient_user

      company_name = network.company&.name || "A company"
      approved = decision.to_s == "approved"

      notify(
        recipient: recipient_user,
        actor: network.company&.user,
        notifiable: network,
        category: :system,
        action: approved ? "network_request_approved" : "network_request_rejected",
        title: approved ? "Partner Request Approved" : "Partner Request Declined",
        message: approved ? "#{company_name} approved your partner request and is now in your network." : "#{company_name} declined your partner request.",
        target_url: "/networks"
      )
    end

    def notify_network_partner_removed(company:, remover:)
      recipient_user = company&.user
      return unless recipient_user && remover
      return if company.tombstoned?

      remover_company = remover.company || remover.companies.active.first
      remover_name = remover_company&.name.presence || remover.display_name || remover.email

      notify(
        recipient: recipient_user,
        actor: remover,
        notifiable: company,
        category: :system,
        action: "network_partner_removed",
        title: "Removed from Partner Network",
        message: "#{remover_name} removed #{company.name} from their network. Both accounts are now disconnected.",
        target_url: "/networks"
      )
    end

    def notify_company_invitation_received(invitation)
      return unless invitation&.company && !invitation.company.tombstoned?

      recipient_user = User.where("LOWER(email) = ?", invitation.email.to_s.strip.downcase).first
      return unless recipient_user

      notify(
        recipient: recipient_user,
        actor: invitation.invited_by,
        notifiable: invitation,
        category: :system,
        action: "company_invitation_received",
        title: "Company Team Invitation",
        message: "#{invitation.inviter_display_name} invited you to join #{invitation.company.name} as #{invitation.role_label}.",
        target_url: "/companies#incoming-company-invitations"
      )
    end

    def notify_company_invitation_decision(invitation, decision:, actor: nil)
      return unless invitation&.company

      accepted = decision.to_s == "accepted"
      actor_name = actor&.display_name.presence || invitation.email
      recipients = [invitation.invited_by, invitation.company.user].compact.uniq
      target_path = "/companies?id=#{invitation.company.slug}#company-team-section"

      recipients.each do |recipient_user|
        notify(
          recipient: recipient_user,
          actor: actor,
          notifiable: invitation,
          category: :system,
          action: accepted ? "company_invitation_accepted" : "company_invitation_declined",
          title: accepted ? "Team Invitation Accepted" : "Team Invitation Declined",
          message: accepted ? "#{actor_name} joined #{invitation.company.name} as #{invitation.role_label}." : "#{actor_name} declined the invitation to join #{invitation.company.name}.",
          target_url: target_path
        )
      end
    end

    def notify_company_member_removed(company:, removed_user:, remover:)
      return unless company && removed_user && remover
      return if removed_user.id == remover.id

      notify(
        recipient: removed_user,
        actor: remover,
        notifiable: company,
        category: :system,
        action: "company_member_removed",
        title: "Removed from Company",
        message: "#{remover.display_name} removed you from #{company.name}.",
        target_url: "/companies"
      )
    end

    def notify_company_member_role_updated(company:, membership:, actor:, previous_role:)
      return unless company && membership&.user && actor
      return if company.tombstoned?
      return if membership.user_id == actor.id

      old_label = CompanyMembership.role_label_for(previous_role)
      new_label = membership.role_label

      notify(
        recipient: membership.user,
        actor: actor,
        notifiable: company,
        category: :system,
        action: "company_member_role_updated",
        title: "Company Role Updated",
        message: "#{actor.display_name} changed your role in #{company.name} from #{old_label} to #{new_label}.",
        target_url: "/companies?id=#{company.slug}#company-team-section"
      )
    end

    def notify_company_announcement_published(announcement)
      return unless announcement&.company && !announcement.company.tombstoned?

      company_name = announcement.company.name
      title_prefix = announcement.category == "urgent" ? "Important Announcement" : "New Announcement"
      preview = announcement.body.to_s.squish.truncate(100)

      announcement.recipient_users.find_each do |recipient_user|
        notify(
          recipient: recipient_user,
          actor: announcement.author,
          notifiable: announcement,
          category: :system,
          action: "company_announcement_published",
          title: "#{title_prefix} from #{company_name}",
          message: "#{announcement.title} — #{preview}",
          target_url: "/messages/announcements#company_announcement_#{announcement.id}"
        )
      end
    end

    def notify_invoice_sent(invoice, recipient_user, actor = nil)
      return unless recipient_user

      target_invoice = resolve_invoice_for_recipient(invoice, recipient_user)
      sender_name = actor&.company&.name || actor&.email || "A partner"
      category_name = invoice.quote? ? "Quotation" : (invoice.credit_note? ? "Credit Note" : "Invoice")

      action_name = if invoice.credit_note?
                      "credit_note_created"
                    elsif invoice.quote?
                      "quote_sent"
                    else
                      "invoice_sent"
                    end

      notify(
        recipient: recipient_user,
        actor: actor || invoice.user,
        notifiable: target_invoice,
        category: :invoices,
        action: action_name,
        title: "New #{category_name} Received",
        message: "#{sender_name} sent you #{category_name} ##{invoice.invoice_number}.",
        target_url: "/invoices/#{target_invoice.id}"
      )
    end

    def notify_invoice_approved(invoice, sender_user, actor = nil)
      return unless sender_user

      target_invoice = resolve_invoice_for_recipient(invoice, sender_user)
      actor_name = actor&.company&.name || actor&.email || "The recipient"
      category_name = invoice.quote? ? "Quotation" : "Invoice"

      notify(
        recipient: sender_user,
        actor: actor,
        notifiable: target_invoice,
        category: :invoices,
        action: invoice.quote? ? "quote_approved" : "invoice_approved",
        title: "#{category_name} Approved",
        message: "#{category_name} ##{invoice.invoice_number} was approved by #{actor_name}.",
        target_url: "/invoices/#{target_invoice.id}"
      )
    end

    def notify_invoice_rejected(invoice, sender_user, actor = nil)
      return unless sender_user

      target_invoice = resolve_invoice_for_recipient(invoice, sender_user)
      actor_name = actor&.company&.name || actor&.email || "The recipient"
      category_name = invoice.quote? ? "Quotation" : "Invoice"

      notify(
        recipient: sender_user,
        actor: actor,
        notifiable: target_invoice,
        category: :invoices,
        action: invoice.quote? ? "quote_rejected" : "invoice_rejected",
        title: "#{category_name} Rejected",
        message: "#{category_name} ##{invoice.invoice_number} was rejected by #{actor_name}.",
        target_url: "/invoices/#{target_invoice.id}"
      )
    end

    def notify_invoice_paid(invoice, counterparty_user, actor = nil)
      return unless counterparty_user

      target_invoice = resolve_invoice_for_recipient(invoice, counterparty_user)

      notify(
        recipient: counterparty_user,
        actor: actor,
        notifiable: target_invoice,
        category: :invoices,
        action: "invoice_paid",
        title: "Invoice Marked as Paid",
        message: "Invoice ##{invoice.invoice_number} was marked as paid.",
        target_url: "/invoices/#{target_invoice.id}"
      )
    end

    def notify_invoice_partially_paid(invoice, counterparty_user, actor = nil, payment = nil)
      return unless counterparty_user

      target_invoice = resolve_invoice_for_recipient(invoice, counterparty_user)
      amount_str = payment ? payment.formatted_amount : "a payment"
      method_str = payment ? " via #{payment.payment_method}" : ""

      notify(
        recipient: counterparty_user,
        actor: actor,
        notifiable: target_invoice,
        category: :invoices,
        action: "invoice_partially_paid",
        title: "Partial Payment Recorded",
        message: "Invoice ##{invoice.invoice_number} received #{amount_str}#{method_str} and is marked as Partially Paid.",
        target_url: "/invoices/#{target_invoice.id}"
      )
    end

    def notify_credit_note_created(credit_note, original_invoice, recipient_user, actor = nil)
      return unless recipient_user

      target_credit_note = resolve_invoice_for_recipient(credit_note, recipient_user)
      sender_name = actor&.company&.name || actor&.email || "A partner"
      orig_num = original_invoice&.invoice_number || "original invoice"

      notify(
        recipient: recipient_user,
        actor: actor || credit_note.user,
        notifiable: target_credit_note,
        category: :invoices,
        action: "credit_note_created",
        title: "Credit Note Issued",
        message: "#{sender_name} issued Credit Note ##{credit_note.invoice_number} for Invoice ##{orig_num}.",
        target_url: "/invoices/#{target_credit_note.id}"
      )
    end

    def notify_recurring_invoice_failed(contract, error_message, actor = nil)
      owner = contract.respond_to?(:user) ? contract.user : nil
      owner ||= contract.sender_user if contract.respond_to?(:sender_user)
      return unless owner

      contract_ref = contract.respond_to?(:invoice_number) ? contract.invoice_number : contract.id
      target_path = "/subscriptions/#{contract.id}"

      notify(
        recipient: owner,
        actor: actor,
        notifiable: contract,
        category: :invoices,
        action: "recurring_invoice_failed",
        title: "Recurring Invoice Generation Failed",
        message: "Failed to generate recurring invoice for contract ##{contract_ref}: #{error_message}",
        target_url: target_path
      )
    end

    def notify_invoice_message(invoice, invoice_message, actor = nil)
      return if invoice.blank? || invoice_message.blank?

      sender_user = actor || invoice_message.user
      category_name = invoice.quote? ? "Quotation" : (invoice.credit_note? ? "Credit Note" : "Invoice")
      author_name = invoice_message.display_author_name
      company_name = invoice_message.display_company_name
      sender_label = if author_name.present? && company_name.present? && author_name != company_name
                       "#{author_name} (#{company_name})"
                     else
                       company_name.presence || author_name
                     end
      preview_body = invoice_message.body.to_s.squish
      attachment_count = invoice_message.attachments.attached? ? invoice_message.attachments.size : 0

      message_text = if preview_body.present? && attachment_count > 0
                       suffix = attachment_count == 1 ? "(1 attachment)" : "(#{attachment_count} attachments)"
                       "#{sender_label}: #{preview_body.truncate(90)} #{suffix}"
                     elsif preview_body.present?
                       "#{sender_label}: #{preview_body.truncate(110)}"
                     elsif attachment_count == 1
                       first_name = InvoiceMessage.sanitize_filename(invoice_message.attachments.first.filename.to_s)
                       "#{sender_label} sent an attachment (#{first_name.truncate(60)})"
                     else
                       "#{sender_label} sent #{attachment_count} attachments"
                     end

      recipients = invoice.conversation_notification_recipients(excluding_user: sender_user)

      # For unsent drafts, notify only same-company teammates and never the recipient company
      if invoice.status == "draft"
        actor_side = invoice.conversation_side_for(sender_user) || invoice.conversation_side_for_invoice
        recipients = recipients.select { |entry| entry[:side] == actor_side }
      end

      recipients.each do |entry|
        recipient_user = entry[:user]
        target_invoice = entry[:invoice]
        next unless recipient_user && target_invoice

        notify(
          recipient: recipient_user,
          actor: sender_user,
          notifiable: target_invoice,
          category: :invoices,
          action: "invoice_message",
          title: "New Message on #{category_name} ##{invoice.invoice_number}",
          message: message_text,
          target_url: "/invoices/#{target_invoice.id}#invoice_conversation_section"
        )
      end
    end

    def notify_invoice_participant_added(invoice:, participant:, actor:)
      return if invoice.blank? || participant&.user.blank? || actor.blank?
      return if participant.user_id == actor.id

      category_name = invoice.quote? ? "Quotation" : (invoice.credit_note? ? "Credit Note" : "Invoice")
      ref_label = invoice.invoice_number.present? ? "#{category_name} ##{invoice.invoice_number}" : category_name

      notify(
        recipient: participant.user,
        actor: actor,
        notifiable: invoice,
        category: :invoices,
        action: "invoice_conversation_participant_added",
        title: "Added to #{ref_label} Conversation",
        message: "#{actor.display_name} added you to the conversation on #{ref_label}.",
        target_url: "/invoices/#{invoice.id}?open_conversation=true#invoice_conversation_section"
      )
    end
  end
end
