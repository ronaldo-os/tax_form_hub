import { hideSkeleton, setupSkeletonSafetyFallback } from './skeleton_loader';

function initViewInvoicePage() {
    hideSkeleton('invoice_show_skeleton', 'invoice_show_content');
    initInvoiceConversation();
}

document.addEventListener('turbo:load', initViewInvoicePage);
document.addEventListener('DOMContentLoaded', initViewInvoicePage);
initViewInvoicePage();

function loadHtml2Pdf() {
    if (typeof html2pdf !== 'undefined') {
        return Promise.resolve();
    }
    return new Promise((resolve, reject) => {
        const script = document.createElement('script');
        script.src = 'https://cdnjs.cloudflare.com/ajax/libs/html2pdf.js/0.10.1/html2pdf.bundle.min.js';
        script.crossOrigin = 'anonymous';
        script.onload = () => resolve();
        script.onerror = () => reject(new Error('Failed to load html2pdf library'));
        document.head.appendChild(script);
    });
}

$(document).on('click', '#download_button', function () {
    const originalInvoice = document.getElementById("invoice_card");
    if (!originalInvoice) return;

    const $trigger = $(this);
    if ($trigger.data('downloading')) return;
    $trigger.data('downloading', true);

    const isDarkMode = document.documentElement.getAttribute('data-theme') === 'dark' || document.documentElement.getAttribute('data-bs-theme') === 'dark';

    let $overlay = $('#pdf-loading-overlay');
    if (!$overlay.length) {
        $overlay = $(`
            <div id="pdf-loading-overlay" style="position: fixed; top: 0; left: 0; width: 100vw; height: 100vh; z-index: 999999; display: flex; flex-direction: column; justify-content: center; align-items: center;">
                <div class="spinner-border pdf-spinner" style="width: 4rem; height: 4rem;" role="status">
                    <span class="visually-hidden">Loading...</span>
                </div>
                <h3 class="mt-4 pdf-text">Downloading PDF...</h3>
                <p class="pdf-subtext">Please do not close this window.</p>
            </div>
        `).appendTo('body');
    }

    if (isDarkMode) {
        $overlay.css({ 'background-color': '#212529', 'color': '#f8f9fa' });
        $overlay.find('.pdf-spinner').removeClass('text-primary').addClass('text-light');
        $overlay.find('.pdf-subtext').css('color', '#adb5bd');
    } else {
        $overlay.css({ 'background-color': '#ffffff', 'color': '#212529' });
        $overlay.find('.pdf-spinner').removeClass('text-light').addClass('text-primary');
        $overlay.find('.pdf-subtext').css('color', '#6c757d');
    }

    $overlay.show();

    // Clone the invoice to avoid modifying the visible page
    const clone = originalInvoice.cloneNode(true);

    // Create a temp container for the clone
    const temp = document.createElement('div');
    temp.classList.add('force-light-mode', 'invoice-card', 'invoice-container');
    temp.setAttribute('data-theme', 'light');
    temp.setAttribute('data-bs-theme', 'light');

    // Position off-screen but visible for rendering
    temp.style.position = 'absolute';
    temp.style.left = '-9999px';
    temp.style.top = '0';
    temp.style.width = '1000px'; // Set a fixed width for consistent PDF layout
    temp.style.backgroundColor = '#ffffff';
    temp.style.color = '#212529';
    temp.style.opacity = '0';
    temp.style.pointerEvents = 'none';
    temp.appendChild(clone);
    document.body.appendChild(temp);

    let invoice = clone;

    // Create a clean container to replace the #invoice_card wrapper
    const content = document.createElement('div');

    // Move all children from invoice card to the clean container
    content.classList.add('invoice-card', 'force-light-mode', 'invoice-container');
    content.setAttribute('data-theme', 'light');
    content.setAttribute('data-bs-theme', 'light');
    content.style.backgroundColor = '#ffffff';
    content.style.color = '#212529';
    while (invoice.firstChild) {
        content.appendChild(invoice.firstChild);
    }

    // Replace the original invoice card with the clean container in the DOM
    invoice.parentNode.replaceChild(content, invoice);

    // Update the invoice variable
    invoice = content;

    // Add page break classes to prevent content from being cut off
    const noBreakElements = invoice.querySelectorAll('table tr, .card, .pdf-no-break, .payment-terms-box, .message-box, .totals-section, .attachment-card, .line-item, .price-adjustment-row');
    noBreakElements.forEach(el => {
        el.style.pageBreakInside = 'avoid';
        el.style.breakInside = 'avoid';
    });

    const tables = invoice.querySelectorAll('table');
    tables.forEach(table => {
        table.style.pageBreakInside = 'auto';
    });

    // Specific styling for PDF: remove card borders and bg-light from attachment sections
    const attachmentContainers = invoice.querySelectorAll('#attachments-section, #modal_new_attachments_preview, #persisted-attachments-container');
    attachmentContainers.forEach(container => {
        container.querySelectorAll('.card').forEach(card => {
            card.style.border = '1px solid white';
            card.style.boxShadow = 'none';
        });
        container.querySelectorAll('.bg-light').forEach(el => {
            el.classList.remove('bg-light');
            el.style.backgroundColor = 'transparent';
        });
    });

    // Always remove the Download button from attachment cards in the PDF
    invoice.querySelectorAll('a.btn.btn-outline-primary, a.btn.btn-sm.btn-outline-primary').forEach(btn => {
        if (btn.textContent.trim() === 'Download') {
            btn.remove();
        }
    });

    // Remove non-renderable elements (embed, object, iframe) that cause html2canvas to fail
    invoice.querySelectorAll('embed, object, iframe').forEach(el => el.remove());

    // Apply slight scaling as requested to prevent cropping
    invoice.style.transform = 'scale(0.99)';
    invoice.style.transformOrigin = 'top left';

    // Wait for all images to load before generating PDF
    const images = Array.from(invoice.querySelectorAll('img'));
    const imagePromises = images.map(img => {
        if (img.complete) return Promise.resolve();
        return new Promise(resolve => {
            img.onload = img.onerror = resolve;
        });
    });

    Promise.all([...imagePromises, loadHtml2Pdf()]).then(() => {
        // Get today's date in YYYY-MM-DD format
        const today = new Date();
        const yyyy = today.getFullYear();
        const mm = String(today.getMonth() + 1).padStart(2, '0');
        const dd = String(today.getDate()).padStart(2, '0');
        const dateStr = `${yyyy}-${mm}-${dd}`;

        const invoiceId = location.pathname.split('/').pop();

        const opt = {
            margin: [9, 9, 9, 9],
            filename: `${dateStr}-invoice-${invoiceId}.pdf`,
            image: { type: 'jpeg', quality: 0.98 },
            html2canvas: {
                scale: 1.5,
                useCORS: true,
                letterRendering: true,
                logging: false
            },
            jsPDF: {
                unit: 'pt',
                format: 'a4',
                orientation: 'portrait',
                compress: true
            },
            pagebreak: {
                mode: ['css', 'legacy'],
                after: '.page-break-after',
                avoid: ['tr', '.card', 'table', '.no-break', '.pdf-no-break', '.payment-terms-box', '.message-box', '.totals-section', '.attachment-card', '.line-item', '.price-adjustment-row']
            }
        };

        if (typeof html2pdf === 'undefined') {
            throw new Error('html2pdf is not available on the page');
        }

        const html = document.documentElement;
        const currentDataTheme = html.getAttribute('data-theme');
        const currentBSTheme = html.getAttribute('data-bs-theme');

        // Disable transitions temporarily to prevent animation during PDF capture
        const noTransitionStyle = document.createElement('style');
        noTransitionStyle.appendChild(
            document.createTextNode(
                `* {
                   -webkit-transition: none !important;
                   -moz-transition: none !important;
                   -o-transition: none !important;
                   -ms-transition: none !important;
                   transition: none !important;
                }`
            )
        );
        document.head.appendChild(noTransitionStyle);

        // Force light mode on root temporarily for high-fidelity capture
        html.setAttribute('data-theme', 'light');
        html.setAttribute('data-bs-theme', 'light');

        html2pdf().set(opt).from(invoice).save().then(() => {
            // Restore themes
            if (currentDataTheme) html.setAttribute('data-theme', currentDataTheme);
            else html.removeAttribute('data-theme');

            if (currentBSTheme) html.setAttribute('data-bs-theme', currentBSTheme);
            else html.removeAttribute('data-bs-theme');

            // Force repaint and restore transitions
            const _ = window.getComputedStyle(noTransitionStyle).opacity;
            if (document.head.contains(noTransitionStyle)) document.head.removeChild(noTransitionStyle);

            // Clean up
            if (document.body.contains(temp)) document.body.removeChild(temp);
        }).catch((error) => {
            console.error('Error generating PDF:', error);

            // Restore themes
            if (currentDataTheme) html.setAttribute('data-theme', currentDataTheme);
            else html.removeAttribute('data-theme');

            if (currentBSTheme) html.setAttribute('data-bs-theme', currentBSTheme);
            else html.removeAttribute('data-bs-theme');

            // Force repaint and restore transitions
            const _ = window.getComputedStyle(noTransitionStyle).opacity;
            if (document.head.contains(noTransitionStyle)) document.head.removeChild(noTransitionStyle);

            alert('Failed to generate PDF. Please check the console for details and try again.');
            if (document.body.contains(temp)) {
                document.body.removeChild(temp);
            }
        }).finally(() => {
            $trigger.data('downloading', false);
            $('#pdf-loading-overlay').hide();
        });
    }).catch((error) => {
        console.error('Error preparing PDF:', error);
        alert('Failed to prepare PDF. Please try again.');
        if (document.body.contains(temp)) document.body.removeChild(temp);
        $trigger.data('downloading', false);
        $('#pdf-loading-overlay').hide();
    });
});

// Handle 'Pay Full Balance' button in payment modals on view page
$(document).on('click', '.fill-full-balance-btn', function (e) {
    e.preventDefault();
    const targetSelector = $(this).data('target');
    const balance = $(this).data('balance');
    if (targetSelector && balance !== undefined) {
        $(targetSelector).val(balance).trigger('change');
    }
});

function scrollConversationToBottom(threadEl) {
    if (!threadEl) return;
    threadEl.scrollTop = threadEl.scrollHeight;
}

function syncConversationGrouping(threadEl) {
    if (!threadEl) return;
    const items = Array.from(threadEl.querySelectorAll('.invoice-message-item'));
    items.forEach((item, idx) => {
        const currKey = item.getAttribute('data-author-key') || (item.classList.contains('is-own') ? 'own' : 'other');
        const prevItem = idx > 0 ? items[idx - 1] : null;
        const nextItem = idx < items.length - 1 ? items[idx + 1] : null;
        const prevKey = prevItem ? (prevItem.getAttribute('data-author-key') || (prevItem.classList.contains('is-own') ? 'own' : 'other')) : null;
        const nextKey = nextItem ? (nextItem.getAttribute('data-author-key') || (nextItem.classList.contains('is-own') ? 'own' : 'other')) : null;

        item.classList.toggle('is-group-first', currKey !== prevKey);
        item.classList.toggle('is-group-last', currKey !== nextKey);
    });
}

const ALLOWED_ATTACHMENT_EXTENSIONS = new Set([
    '.pdf', '.jpg', '.jpeg', '.png', '.webp', '.gif', '.csv', '.txt'
]);

const PREVIEWABLE_IMAGE_EXTENSIONS = new Set([
    '.jpg', '.jpeg', '.png', '.webp', '.gif'
]);

function formatFileBytes(bytes) {
    const value = Number(bytes) || 0;
    if (value < 1024) return `${value} B`;
    if (value < 1024 * 1024) return `${(value / 1024).toFixed(value < 10 * 1024 ? 1 : 0)} KB`;
    return `${(value / (1024 * 1024)).toFixed(1)} MB`;
}

function getFileExtension(filename) {
    const name = String(filename || '');
    const dot = name.lastIndexOf('.');
    return dot > 0 ? name.slice(dot).toLowerCase() : '';
}

function isSafeAttachmentUrl(url) {
    return typeof url === 'string' && url.startsWith('/invoices/');
}

function createDownloadIconSvg() {
    const ns = 'http://www.w3.org/2000/svg';
    const svg = document.createElementNS(ns, 'svg');
    svg.setAttribute('width', '15');
    svg.setAttribute('height', '15');
    svg.setAttribute('viewBox', '0 0 24 24');
    svg.setAttribute('fill', 'none');

    const path = document.createElementNS(ns, 'path');
    path.setAttribute('d', 'M12 4v11m0 0l-4-4m4 4l4-4M5 20h14');
    path.setAttribute('stroke', 'currentColor');
    path.setAttribute('stroke-width', '1.8');
    path.setAttribute('stroke-linecap', 'round');
    path.setAttribute('stroke-linejoin', 'round');
    svg.appendChild(path);

    return svg;
}

function buildAttachmentsContainer(attachments, fullTime, threadEl) {
    if (!Array.isArray(attachments) || attachments.length === 0) return null;

    const container = document.createElement('div');
    container.className = 'invoice-message-attachments';

    attachments.forEach((att) => {
        if (!att || !isSafeAttachmentUrl(att.download_url)) return;

        const filename = String(att.filename || 'attachment');
        const sizeLabel = formatFileBytes(att.byte_size);

        if (att.is_image && isSafeAttachmentUrl(att.preview_url)) {
            const link = document.createElement('a');
            link.href = att.download_url;
            link.setAttribute('download', filename);
            link.className = 'invoice-message-image-link';
            link.title = fullTime ? `${filename} (${sizeLabel}) — ${fullTime}` : `${filename} (${sizeLabel})`;

            const img = document.createElement('img');
            img.src = att.preview_url;
            img.alt = filename;
            img.className = 'invoice-message-image-thumb';
            img.loading = 'lazy';
            if (threadEl) {
                img.addEventListener('load', () => scrollConversationToBottom(threadEl), { once: true });
            }

            link.appendChild(img);
            container.appendChild(link);
        } else {
            const card = document.createElement('a');
            card.href = att.download_url;
            card.setAttribute('download', filename);
            card.className = 'invoice-message-file-card';
            card.title = `Download ${filename} (${sizeLabel})`;

            const badge = document.createElement('span');
            badge.className = 'invoice-message-file-badge';
            badge.setAttribute('aria-hidden', 'true');
            badge.textContent = String(att.extension_label || 'FILE');

            const meta = document.createElement('span');
            meta.className = 'invoice-message-file-meta';

            const nameSpan = document.createElement('span');
            nameSpan.className = 'invoice-message-file-name';
            nameSpan.textContent = filename;

            const sizeSpan = document.createElement('span');
            sizeSpan.className = 'invoice-message-file-size';
            sizeSpan.textContent = sizeLabel;

            meta.appendChild(nameSpan);
            meta.appendChild(sizeSpan);

            const dlIcon = document.createElement('span');
            dlIcon.className = 'invoice-message-file-download';
            dlIcon.setAttribute('aria-hidden', 'true');
            dlIcon.appendChild(createDownloadIconSvg());

            card.appendChild(badge);
            card.appendChild(meta);
            card.appendChild(dlIcon);
            container.appendChild(card);
        }
    });

    return container.childNodes.length > 0 ? container : null;
}

function buildInvoiceMessageElement(msg, threadEl) {
    const isOwn = Boolean(msg.is_own);
    const companyName = (msg.author_company_name || '').trim();
    const authorName = (msg.author_name || '').trim();
    const primaryLabel = (authorName && companyName && authorName !== companyName && authorName !== 'Deleted User')
        ? `${authorName} · ${companyName}`
        : (companyName || authorName || 'User');

    const article = document.createElement('article');
    article.className = 'invoice-message-item ' + (isOwn ? 'is-own' : 'is-counterparty') + ' is-group-last';
    article.id = 'invoice_message_' + msg.id;
    article.setAttribute('data-message-id', String(msg.id));
    article.setAttribute('data-sender-role', msg.sender_role || 'sender');
    article.setAttribute('data-author-key', (isOwn ? 'own:' : 'other:') + (msg.user_id || primaryLabel));

    if (!isOwn) {
        const avatarSlot = document.createElement('div');
        avatarSlot.className = 'invoice-message-avatar-slot';
        avatarSlot.setAttribute('aria-hidden', 'true');

        const avatar = document.createElement('div');
        avatar.className = 'invoice-message-avatar';
        avatar.textContent = msg.author_initials || '?';

        avatarSlot.appendChild(avatar);
        article.appendChild(avatarSlot);
    }

    const stack = document.createElement('div');
    stack.className = 'invoice-message-stack';

    if (!isOwn) {
        const authorSpan = document.createElement('span');
        authorSpan.className = 'invoice-message-author';
        authorSpan.textContent = primaryLabel;
        stack.appendChild(authorSpan);
    }

    const attachmentsEl = buildAttachmentsContainer(msg.attachments, msg.created_at_display, threadEl);
    if (attachmentsEl) {
        stack.appendChild(attachmentsEl);
    }

    const bodyText = String(msg.body || '');
    if (bodyText.length > 0) {
        const bubble = document.createElement('div');
        bubble.className = 'invoice-message-bubble';
        if (msg.created_at_display) {
            bubble.setAttribute('title', msg.created_at_display);
        }

        const bodyEl = document.createElement('div');
        bodyEl.className = 'invoice-message-body';
        bodyEl.textContent = bodyText;
        bubble.appendChild(bodyEl);
        stack.appendChild(bubble);
    }

    const timeEl = document.createElement('time');
    timeEl.className = 'invoice-message-time';
    if (msg.created_at_iso) {
        timeEl.setAttribute('datetime', msg.created_at_iso);
    }
    timeEl.textContent = msg.created_at_short || msg.created_at_display || '';

    stack.appendChild(timeEl);
    article.appendChild(stack);

    return article;
}

function syncConversationCountBadges(count) {
    const safeCount = Math.max(0, Number(count) || 0);
    const countBadge = document.getElementById('invoice_conversation_count');
    if (countBadge) {
        countBadge.textContent = String(safeCount);
    }
    const triggerBadge = document.getElementById('invoice_conversation_btn_badge');
    if (triggerBadge) {
        triggerBadge.textContent = String(safeCount);
        triggerBadge.classList.toggle('d-none', safeCount === 0);
    }
    const tabBadge = document.getElementById('invoice_drawer_messages_tab_count');
    if (tabBadge) {
        tabBadge.textContent = String(safeCount);
        tabBadge.classList.toggle('d-none', safeCount === 0);
    }
}

function getDrawerActivityTone(action) {
    switch (action) {
        case 'invoice_paid':
        case 'marked_as_paid':
        case 'payment_recorded':
        case 'tax_processed':
        case 'processed':
        case 'invoice_unarchived':
        case 'unarchived':
        case 'approved':
            return 'success';
        case 'tax_submitted':
        case 'invoice_sent':
        case 'quote_sent':
        case 'reviewed':
        case 'tax_status_updated':
            return 'info';
        case 'invoice_created':
        case 'invoice_status_changed':
        case 'status_changed':
            return 'primary';
        case 'payment_removed':
        case 'rejected':
            return 'danger';
        case 'invoice_amount_updated':
        case 'amount_updated':
        case 'credit_note_created':
            return 'warning';
        default:
            return 'neutral';
    }
}

function formatDrawerActionLabel(action) {
    const map = {
        invoice_created: 'Created',
        invoice_paid: 'Paid',
        marked_as_paid: 'Paid',
        payment_recorded: 'Payment',
        payment_removed: 'Payment Removed',
        approved: 'Approved',
        rejected: 'Rejected',
        invoice_amount_updated: 'Amount Change',
        amount_updated: 'Amount Change',
        invoice_status_changed: 'Status Update',
        status_changed: 'Status Update',
        invoice_sent: 'Sent',
        quote_sent: 'Sent',
        invoice_updated: 'Updated',
        tax_submitted: 'Submitted',
        tax_status_updated: 'Status Update',
        reviewed: 'Reviewed',
        tax_processed: 'Processed',
        processed: 'Processed',
        invoice_archived: 'Archived',
        archived: 'Archived',
        invoice_unarchived: 'Restored',
        unarchived: 'Restored',
        credit_note_created: 'Credit Note'
    };
    const key = String(action || '');
    return map[key] || key.replace(/_/g, ' ').replace(/\b\w/g, (l) => l.toUpperCase());
}

function formatDrawerCurrency(amount, currency = 'PHP') {
    const val = parseFloat(amount);
    if (Number.isNaN(val)) return String(amount || '');
    return `${currency} ${val.toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
}

function capitalizeDrawerText(str) {
    const val = String(str || '');
    return val ? val.charAt(0).toUpperCase() + val.slice(1) : '';
}

function createCompanyIconSvg() {
    const ns = 'http://www.w3.org/2000/svg';
    const svg = document.createElementNS(ns, 'svg');
    svg.setAttribute('width', '12');
    svg.setAttribute('height', '12');
    svg.setAttribute('viewBox', '0 0 24 24');
    svg.setAttribute('fill', 'none');
    svg.setAttribute('stroke', 'currentColor');
    svg.setAttribute('stroke-width', '1.7');
    svg.setAttribute('stroke-linecap', 'round');
    svg.setAttribute('stroke-linejoin', 'round');
    svg.setAttribute('aria-hidden', 'true');

    const rect = document.createElementNS(ns, 'rect');
    rect.setAttribute('x', '4');
    rect.setAttribute('y', '2');
    rect.setAttribute('width', '16');
    rect.setAttribute('height', '20');
    rect.setAttribute('rx', '2');
    svg.appendChild(rect);

    const door = document.createElementNS(ns, 'path');
    door.setAttribute('d', 'M9 22v-4h6v4');
    svg.appendChild(door);

    return svg;
}

function buildDrawerMetadataDetails(metadata, action) {
    if (!metadata || typeof metadata !== 'object') return null;

    const container = document.createElement('div');
    container.className = 'invoice-activity-meta-box';
    let hasContent = false;

    if (metadata.old_amount !== undefined && metadata.new_amount !== undefined) {
        const row = document.createElement('div');
        row.className = 'invoice-activity-meta-row';

        const label = document.createElement('span');
        label.className = 'invoice-activity-meta-label';
        label.textContent = 'Amount:';
        row.appendChild(label);

        const oldVal = document.createElement('span');
        oldVal.className = 'text-danger text-decoration-line-through tabular-nums';
        oldVal.textContent = formatDrawerCurrency(metadata.old_amount, metadata.currency || 'PHP');
        row.appendChild(oldVal);

        const arrow = document.createElement('span');
        arrow.className = 'invoice-activity-meta-arrow';
        arrow.textContent = '→';
        row.appendChild(arrow);

        const newVal = document.createElement('span');
        newVal.className = 'text-success fw-semibold tabular-nums';
        newVal.textContent = formatDrawerCurrency(metadata.new_amount, metadata.currency || 'PHP');
        row.appendChild(newVal);

        container.appendChild(row);
        hasContent = true;
    }

    if (metadata.old_status && metadata.new_status) {
        const row = document.createElement('div');
        row.className = 'invoice-activity-meta-row';

        const label = document.createElement('span');
        label.className = 'invoice-activity-meta-label';
        label.textContent = 'Status:';
        row.appendChild(label);

        const oldChip = document.createElement('span');
        oldChip.className = 'invoice-activity-chip invoice-activity-chip--neutral';
        oldChip.textContent = capitalizeDrawerText(metadata.old_status);
        row.appendChild(oldChip);

        const arrow = document.createElement('span');
        arrow.className = 'invoice-activity-meta-arrow';
        arrow.textContent = '→';
        row.appendChild(arrow);

        const newChip = document.createElement('span');
        newChip.className = 'invoice-activity-chip invoice-activity-chip--primary';
        newChip.textContent = capitalizeDrawerText(metadata.new_status);
        row.appendChild(newChip);

        container.appendChild(row);
        hasContent = true;
    }

    if (metadata.form_2307_attached || metadata.deposit_slip_attached) {
        const row = document.createElement('div');
        row.className = 'invoice-activity-meta-row';

        const label = document.createElement('span');
        label.className = 'invoice-activity-meta-label';
        label.textContent = 'Documents:';
        row.appendChild(label);

        if (metadata.form_2307_attached) {
            const f2307 = document.createElement('span');
            f2307.className = 'invoice-activity-chip invoice-activity-chip--info';
            f2307.textContent = 'Form 2307';
            row.appendChild(f2307);
        }

        if (metadata.deposit_slip_attached) {
            const ds = document.createElement('span');
            ds.className = 'invoice-activity-chip invoice-activity-chip--success';
            const count = Number(metadata.deposit_slip_count) || 1;
            ds.textContent = count > 1 ? `Deposit Slips (${count})` : 'Deposit Slip';
            row.appendChild(ds);
        }

        container.appendChild(row);
        hasContent = true;
    }

    if (action === 'payment_recorded' && (metadata.amount_paid !== undefined || metadata.reference_number)) {
        const row = document.createElement('div');
        row.className = 'invoice-activity-meta-row';

        if (metadata.payment_method) {
            const methodChip = document.createElement('span');
            methodChip.className = 'invoice-activity-chip invoice-activity-chip--neutral';
            methodChip.textContent = String(metadata.payment_method);
            row.appendChild(methodChip);
        }

        if (metadata.reference_number) {
            const refCode = document.createElement('code');
            refCode.className = 'invoice-activity-code';
            refCode.textContent = `Ref: ${metadata.reference_number}`;
            row.appendChild(refCode);
        }

        if (metadata.amount_paid !== undefined && metadata.amount_paid !== null) {
            const amtSpan = document.createElement('span');
            amtSpan.className = 'text-success fw-semibold tabular-nums';
            amtSpan.textContent = formatDrawerCurrency(metadata.amount_paid, metadata.currency || 'PHP');
            row.appendChild(amtSpan);
        }

        container.appendChild(row);
        hasContent = true;
    }

    if (action === 'invoice_created' && metadata.total !== undefined && metadata.total !== null) {
        const row = document.createElement('div');
        row.className = 'invoice-activity-meta-row';

        const totalSpan = document.createElement('span');
        totalSpan.className = 'tabular-nums';
        totalSpan.textContent = `Invoice Total: ${formatDrawerCurrency(metadata.total, metadata.currency || 'PHP')}`;
        row.appendChild(totalSpan);

        container.appendChild(row);
        hasContent = true;
    }

    return hasContent ? container : null;
}

function showRecordPaymentModalById(invoiceId) {
    const targetModal = document.getElementById(`recordPaymentModal-${invoiceId}`);
    if (!targetModal) return;

    try {
        const bs = (typeof bootstrap !== 'undefined' && bootstrap?.Modal)
            ? bootstrap
            : (window.bootstrap?.Modal ? window.bootstrap : null);
        if (bs && bs.Modal) {
            const instance = bs.Modal.getOrCreateInstance
                ? bs.Modal.getOrCreateInstance(targetModal)
                : new bs.Modal(targetModal);
            instance.show();
            return;
        }
    } catch (_err) { }

    if (window.$ && typeof window.$(targetModal).modal === 'function') {
        window.$(targetModal).modal('show');
    }
}

function initInvoiceConversation() {
    const section = document.getElementById('invoice_conversation_section');
    if (!section) return;

    const backdrop = document.getElementById('invoice_conversation_backdrop');
    const openBtn = document.getElementById('open_invoice_conversation_btn');
    const closeBtn = document.getElementById('close_invoice_conversation_btn');
    const thread = document.getElementById('invoice_messages_list');
    const textarea = document.getElementById('invoice_message_body');
    const tabMessages = document.getElementById('invoice_drawer_tab_messages');
    const tabActivity = document.getElementById('invoice_drawer_tab_activity');
    const panelMessages = document.getElementById('invoice_drawer_panel_messages');
    const panelActivity = document.getElementById('invoice_drawer_panel_activity');
    const participantsToggleBtn = document.getElementById('invoice_participants_toggle_btn');
    const participantsPopover = document.getElementById('invoice_participants_popover');
    const participantsCloseBtn = document.getElementById('close_invoice_participants_btn');
    const participantsListEl = document.getElementById('invoice_participants_list');
    const participantsFeedbackEl = document.getElementById('invoice_participants_feedback');
    const addParticipantForm = document.getElementById('invoice_add_participant_form');
    const addParticipantSelect = document.getElementById('invoice_participant_user_id');
    const addParticipantBtn = document.getElementById('invoice_add_participant_btn');
    const addParticipantEmptyEl = document.getElementById('invoice_add_participant_empty');

    let activeTab = 'messages';
    let activityLoaded = false;
    let activityLoading = false;
    let activityDirty = false;
    let participantsBusy = false;

    function isParticipantsOpen() {
        return Boolean(participantsPopover && !participantsPopover.hidden);
    }

    function setParticipantsFeedback(message, isError = false) {
        if (!participantsFeedbackEl) return;
        if (!message) {
            participantsFeedbackEl.textContent = '';
            participantsFeedbackEl.classList.add('d-none');
            participantsFeedbackEl.classList.remove('is-error', 'is-success');
            return;
        }
        participantsFeedbackEl.textContent = message;
        participantsFeedbackEl.classList.remove('d-none', 'is-error', 'is-success');
        participantsFeedbackEl.classList.add(isError ? 'is-error' : 'is-success');
    }

    function closeParticipantsPopover(restoreFocus = false) {
        if (!participantsPopover) return;
        participantsPopover.hidden = true;
        if (participantsToggleBtn) {
            participantsToggleBtn.setAttribute('aria-expanded', 'false');
            participantsToggleBtn.classList.remove('is-open');
            if (restoreFocus) participantsToggleBtn.focus();
        }
    }

    function openParticipantsPopover() {
        if (!participantsPopover) return;
        setParticipantsFeedback('');
        participantsPopover.hidden = false;
        if (participantsToggleBtn) {
            participantsToggleBtn.setAttribute('aria-expanded', 'true');
            participantsToggleBtn.classList.add('is-open');
        }
        refreshParticipantsList();
    }

    function buildParticipantRowElement(p) {
        const row = document.createElement('div');
        row.className = 'invoice-participant-row';
        row.setAttribute('data-user-id', String(p.user_id || ''));

        const identity = document.createElement('div');
        identity.className = 'invoice-participant-identity';

        const avatar = document.createElement('div');
        avatar.className = 'invoice-participant-avatar';
        avatar.setAttribute('aria-hidden', 'true');
        avatar.textContent = p.initials || 'U';
        identity.appendChild(avatar);

        const meta = document.createElement('div');
        meta.className = 'invoice-participant-meta';

        const nameLine = document.createElement('div');
        nameLine.className = 'invoice-participant-name-line';

        const nameSpan = document.createElement('span');
        nameSpan.className = 'invoice-participant-name';
        nameSpan.textContent = p.name || 'User';
        nameLine.appendChild(nameSpan);

        if (p.is_self) {
            const youTag = document.createElement('span');
            youTag.className = 'invoice-participant-tag';
            youTag.textContent = 'You';
            nameLine.appendChild(youTag);
        }

        if (p.is_primary) {
            const primaryPill = document.createElement('span');
            primaryPill.className = 'invoice-participant-role is-primary';
            primaryPill.textContent = 'Primary';
            nameLine.appendChild(primaryPill);
        } else if (p.company_role_label) {
            const rolePill = document.createElement('span');
            rolePill.className = 'invoice-participant-role';
            rolePill.textContent = p.company_role_label;
            nameLine.appendChild(rolePill);
        }

        meta.appendChild(nameLine);

        const subtext = document.createElement('div');
        subtext.className = 'invoice-participant-subtext';
        subtext.textContent = p.is_own_company ? (p.email || p.company_name || '') : (p.company_name || '');
        meta.appendChild(subtext);

        identity.appendChild(meta);
        row.appendChild(identity);

        if (p.can_remove && typeof p.remove_url === 'string' && p.remove_url.startsWith('/invoices/')) {
            const removeBtn = document.createElement('button');
            removeBtn.type = 'button';
            removeBtn.className = 'invoice-participant-remove-btn';
            removeBtn.setAttribute('data-remove-url', p.remove_url);
            removeBtn.setAttribute('data-user-name', p.name || 'Participant');
            removeBtn.textContent = p.is_self ? 'Leave' : 'Remove';
            row.appendChild(removeBtn);
        }

        return row;
    }

    function renderParticipantsPayload(payload) {
        if (!payload || !payload.ok) return;

        const participants = Array.isArray(payload.participants) ? payload.participants : [];
        const addable = Array.isArray(payload.addable_colleagues) ? payload.addable_colleagues : [];
        const total = participants.length;

        const headerCount = document.getElementById('invoice_participants_count');
        if (headerCount) headerCount.textContent = String(total);

        const popoverCount = document.getElementById('invoice_participants_popover_count');
        if (popoverCount) {
            popoverCount.textContent = `${total} ${total === 1 ? 'person' : 'people'}`;
        }

        if (participantsListEl) {
            participantsListEl.replaceChildren();

            const ownSide = participants.filter((p) => p.is_own_company);
            const otherSide = participants.filter((p) => !p.is_own_company);
            const viewerCompanyName = payload.viewer_company_name || section.getAttribute('data-viewer-company-name') || 'Your Company';

            if (ownSide.length > 0) {
                const ownGroup = document.createElement('div');
                ownGroup.className = 'invoice-participants-group';
                ownGroup.setAttribute('data-participant-group', 'own');

                const label = document.createElement('div');
                label.className = 'invoice-participants-group-label';
                label.textContent = `${viewerCompanyName} (Your Company)`;
                ownGroup.appendChild(label);

                ownSide.forEach((p) => ownGroup.appendChild(buildParticipantRowElement(p)));
                participantsListEl.appendChild(ownGroup);
            }

            if (otherSide.length > 0) {
                const otherGroup = document.createElement('div');
                otherGroup.className = 'invoice-participants-group';
                otherGroup.setAttribute('data-participant-group', 'counterparty');

                const label = document.createElement('div');
                label.className = 'invoice-participants-group-label';
                label.textContent = (otherSide[0] && otherSide[0].company_name) || 'Counterparty';
                otherGroup.appendChild(label);

                otherSide.forEach((p) => otherGroup.appendChild(buildParticipantRowElement(p)));
                participantsListEl.appendChild(otherGroup);
            }
        }

        if (addParticipantSelect && addParticipantForm) {
            addParticipantSelect.replaceChildren();
            const promptOpt = document.createElement('option');
            promptOpt.value = '';
            promptOpt.textContent = 'Select a team member';
            addParticipantSelect.appendChild(promptOpt);

            addable.forEach((colleague) => {
                const opt = document.createElement('option');
                opt.value = String(colleague.user_id);
                opt.textContent = colleague.role_label
                    ? `${colleague.name} (${colleague.role_label})`
                    : colleague.name;
                addParticipantSelect.appendChild(opt);
            });

            const hasAddable = addable.length > 0 && !payload.locked;
            addParticipantForm.classList.toggle('d-none', !hasAddable);
            if (addParticipantEmptyEl) {
                addParticipantEmptyEl.classList.toggle('d-none', hasAddable || Boolean(payload.locked));
            }
        }
    }

    async function refreshParticipantsList() {
        const participantsUrl = section.getAttribute('data-participants-url') || '';
        if (!participantsUrl.startsWith('/invoices/')) return;

        try {
            const response = await fetch(participantsUrl, {
                method: 'GET',
                headers: {
                    'Accept': 'application/json',
                    'X-Requested-With': 'XMLHttpRequest'
                },
                credentials: 'same-origin'
            });
            if (!response.ok) return;
            const payload = await response.json();
            if (payload && payload.ok) {
                renderParticipantsPayload(payload);
            }
        } catch (_err) { }
    }

    function isDrawerOpen() {
        return section.classList.contains('is-open');
    }

    function getCsrfToken() {
        const meta = document.querySelector('meta[name="csrf-token"]');
        return meta ? meta.getAttribute('content') : '';
    }

    function setDrawerActivityInlineError(message) {
        const inlineErr = document.getElementById('invoice_drawer_activity_inline_error');
        if (!inlineErr) return;
        if (message) {
            inlineErr.textContent = message;
            inlineErr.classList.remove('d-none');
        } else {
            inlineErr.textContent = '';
            inlineErr.classList.add('d-none');
        }
    }

    function renderDrawerPaymentReceipts(summary) {
        const paymentSection = document.getElementById('invoice_drawer_payment_section');
        if (!paymentSection) return;

        if (!summary) {
            paymentSection.classList.add('d-none');
            return;
        }

        const statusBadge = document.getElementById('invoice_drawer_payment_status_badge');
        const subtextEl = document.getElementById('invoice_drawer_payment_subtext');
        const recordBtn = document.getElementById('invoice_drawer_record_payment_btn');
        const recordBtnText = document.getElementById('invoice_drawer_record_payment_btn_text');
        const emptyRecordBtn = document.getElementById('invoice_drawer_payment_empty_record_btn');
        const grandTotalEl = document.getElementById('invoice_drawer_payment_grand_total');
        const totalPaidEl = document.getElementById('invoice_drawer_payment_total_paid');
        const remainingEl = document.getElementById('invoice_drawer_payment_remaining');
        const progressBarEl = document.getElementById('invoice_drawer_payment_progress_bar');
        const percentEl = document.getElementById('invoice_drawer_payment_percent');
        const listEl = document.getElementById('invoice_drawer_payment_list');
        const emptyEl = document.getElementById('invoice_drawer_payment_empty');

        const paymentsCount = Number(summary.payments_count) || 0;
        if (subtextEl) {
            subtextEl.textContent = paymentsCount > 0
                ? (paymentsCount === 1 ? '1 transaction' : `${paymentsCount} transactions`)
                : '';
        }

        if (statusBadge) {
            statusBadge.textContent = summary.status_title || summary.status || '';
            statusBadge.className = `badge rounded-pill invoice-activity-status-badge ${summary.status_badge_class || 'bg-secondary'}`;
        }

        const openPaymentModalHandler = (e) => {
            e.preventDefault();
            closeConversationDrawer(false);
            showRecordPaymentModalById(summary.invoice_id);
        };

        if (summary.can_record_payment) {
            if (recordBtn) {
                recordBtn.classList.remove('d-none');
                if (recordBtnText) {
                    recordBtnText.textContent = paymentsCount > 0 ? 'Add Payment' : 'Mark as Partially Paid';
                }
                recordBtn.onclick = openPaymentModalHandler;
            }
            if (emptyRecordBtn) {
                emptyRecordBtn.classList.remove('d-none');
                emptyRecordBtn.onclick = openPaymentModalHandler;
            }
        } else {
            if (recordBtn) recordBtn.classList.add('d-none');
            if (emptyRecordBtn) emptyRecordBtn.classList.add('d-none');
        }

        if (grandTotalEl) grandTotalEl.textContent = summary.formatted_grand_total || '-';
        if (totalPaidEl) totalPaidEl.textContent = summary.formatted_total_paid || '-';
        if (remainingEl) {
            remainingEl.textContent = summary.formatted_remaining_balance || '-';
            remainingEl.classList.toggle('text-danger', Number(summary.remaining_balance) > 0);
        }

        const pct = Math.min(Math.max(Number(summary.percent_paid) || 0, 0), 100);
        if (progressBarEl) {
            progressBarEl.style.width = `${pct}%`;
            progressBarEl.setAttribute('aria-valuenow', String(pct));
            progressBarEl.classList.toggle('is-complete', pct === 100);
        }
        if (percentEl) {
            percentEl.textContent = `${pct}%`;
        }

        const payments = Array.isArray(summary.payments) ? summary.payments : [];
        if (listEl) listEl.replaceChildren();

        if (payments.length > 0 && listEl) {
            listEl.classList.remove('d-none');
            if (emptyEl) emptyEl.classList.add('d-none');

            payments.forEach((payment) => {
                const card = document.createElement('div');
                card.className = 'invoice-activity-receipt-item';

                const topRow = document.createElement('div');
                topRow.className = 'invoice-activity-receipt-top';

                const leftMeta = document.createElement('div');
                leftMeta.className = 'invoice-activity-receipt-left';

                const dateSpan = document.createElement('span');
                dateSpan.className = 'invoice-activity-receipt-date tabular-nums';
                dateSpan.textContent = payment.payment_date || '';
                leftMeta.appendChild(dateSpan);

                if (payment.payment_method) {
                    const methodChip = document.createElement('span');
                    methodChip.className = 'invoice-activity-chip invoice-activity-chip--neutral';
                    methodChip.textContent = payment.payment_method;
                    leftMeta.appendChild(methodChip);
                }

                const amountSpan = document.createElement('span');
                amountSpan.className = 'invoice-activity-receipt-amount text-success tabular-nums';
                amountSpan.textContent = payment.formatted_amount || '';

                topRow.appendChild(leftMeta);
                topRow.appendChild(amountSpan);
                card.appendChild(topRow);

                const bottomRow = document.createElement('div');
                bottomRow.className = 'invoice-activity-receipt-bottom';

                const detailsGroup = document.createElement('div');
                detailsGroup.className = 'invoice-activity-receipt-details';

                if (payment.reference_number) {
                    const refCode = document.createElement('code');
                    refCode.className = 'invoice-activity-code';
                    refCode.textContent = payment.reference_number;
                    detailsGroup.appendChild(refCode);
                }

                if (payment.user_email) {
                    const recorder = document.createElement('span');
                    recorder.className = 'invoice-activity-receipt-user';
                    recorder.textContent = payment.user_email;
                    detailsGroup.appendChild(recorder);
                }

                bottomRow.appendChild(detailsGroup);

                if (payment.can_delete && typeof payment.delete_path === 'string' && payment.delete_path.startsWith('/invoices/')) {
                    const actionWrap = document.createElement('div');
                    actionWrap.className = 'invoice-activity-receipt-actions';

                    const removeBtn = document.createElement('button');
                    removeBtn.type = 'button';
                    removeBtn.className = 'invoice-activity-danger-link';
                    removeBtn.textContent = 'Remove';

                    const confirmWrap = document.createElement('span');
                    confirmWrap.className = 'invoice-activity-inline-confirm d-none';

                    const confirmBtn = document.createElement('button');
                    confirmBtn.type = 'button';
                    confirmBtn.className = 'invoice-activity-danger-link is-strong';
                    confirmBtn.textContent = 'Confirm';

                    const cancelBtn = document.createElement('button');
                    cancelBtn.type = 'button';
                    cancelBtn.className = 'invoice-activity-subtle-link';
                    cancelBtn.textContent = 'Cancel';

                    removeBtn.addEventListener('click', () => {
                        setDrawerActivityInlineError('');
                        removeBtn.classList.add('d-none');
                        confirmWrap.classList.remove('d-none');
                    });

                    cancelBtn.addEventListener('click', () => {
                        confirmWrap.classList.add('d-none');
                        removeBtn.classList.remove('d-none');
                    });

                    confirmBtn.addEventListener('click', async () => {
                        confirmBtn.disabled = true;
                        cancelBtn.disabled = true;
                        setDrawerActivityInlineError('');
                        try {
                            const res = await fetch(payment.delete_path, {
                                method: 'DELETE',
                                headers: {
                                    'X-CSRF-Token': getCsrfToken(),
                                    'Accept': 'application/json',
                                    'X-Requested-With': 'XMLHttpRequest'
                                },
                                credentials: 'same-origin'
                            });
                            if (!res.ok) {
                                throw new Error('Failed to remove payment receipt.');
                            }
                            await loadDrawerActivities(true);
                        } catch (err) {
                            setDrawerActivityInlineError(err.message || 'Unable to remove payment receipt.');
                            confirmBtn.disabled = false;
                            cancelBtn.disabled = false;
                            confirmWrap.classList.add('d-none');
                            removeBtn.classList.remove('d-none');
                        }
                    });

                    confirmWrap.appendChild(confirmBtn);
                    confirmWrap.appendChild(cancelBtn);
                    actionWrap.appendChild(removeBtn);
                    actionWrap.appendChild(confirmWrap);
                    bottomRow.appendChild(actionWrap);
                }

                card.appendChild(bottomRow);

                if (payment.notes && String(payment.notes).trim().length > 0) {
                    const noteEl = document.createElement('div');
                    noteEl.className = 'invoice-activity-receipt-note';
                    noteEl.textContent = String(payment.notes).trim();
                    card.appendChild(noteEl);
                }

                listEl.appendChild(card);
            });
        } else {
            if (listEl) listEl.classList.add('d-none');
            if (emptyEl) emptyEl.classList.remove('d-none');
        }

        paymentSection.classList.remove('d-none');
    }

    function renderDrawerActivityItems(activities) {
        const listEl = document.getElementById('invoice_drawer_activity_list');
        const emptyEl = document.getElementById('invoice_drawer_activity_empty');
        if (!listEl) return;

        listEl.replaceChildren();
        const items = Array.isArray(activities) ? activities : [];

        if (items.length === 0) {
            listEl.classList.add('d-none');
            if (emptyEl) emptyEl.classList.remove('d-none');
            return;
        }

        listEl.classList.remove('d-none');
        if (emptyEl) emptyEl.classList.add('d-none');

        items.forEach((act, idx) => {
            const tone = getDrawerActivityTone(act.action);
            const li = document.createElement('li');
            li.className = `invoice-activity-item is-tone-${tone}`;
            li.setAttribute('data-activity-id', String(act.id || idx));

            const rail = document.createElement('div');
            rail.className = 'invoice-activity-rail';
            rail.setAttribute('aria-hidden', 'true');

            const dot = document.createElement('span');
            dot.className = `invoice-activity-dot is-tone-${tone}`;
            rail.appendChild(dot);

            const body = document.createElement('div');
            body.className = 'invoice-activity-item-body';

            const head = document.createElement('div');
            head.className = 'invoice-activity-item-head';

            const badge = document.createElement('span');
            badge.className = `invoice-activity-chip invoice-activity-chip--${tone}`;
            badge.textContent = formatDrawerActionLabel(act.action);
            head.appendChild(badge);

            const timeWrap = document.createElement('span');
            timeWrap.className = 'invoice-activity-item-time tabular-nums';
            const datePart = act.formatted_date || '';
            const relPart = act.time_ago ? ` · ${act.time_ago}` : '';
            timeWrap.textContent = `${datePart}${relPart}`.trim();
            if (act.formatted_time) {
                timeWrap.title = `${datePart} at ${act.formatted_time}`;
            }
            head.appendChild(timeWrap);
            body.appendChild(head);

            const desc = document.createElement('p');
            desc.className = 'invoice-activity-item-desc mb-0';
            desc.textContent = act.description || 'Activity recorded';
            body.appendChild(desc);

            if (act.company_name && String(act.company_name).trim().length > 0) {
                const companyRow = document.createElement('div');
                companyRow.className = 'invoice-activity-item-company';
                companyRow.appendChild(createCompanyIconSvg());
                const companyName = document.createElement('span');
                companyName.textContent = String(act.company_name).trim();
                companyRow.appendChild(companyName);
                body.appendChild(companyRow);
            }

            if (act.metadata && typeof act.metadata === 'object' && Object.keys(act.metadata).length > 0) {
                const metaBox = buildDrawerMetadataDetails(act.metadata, act.action);
                if (metaBox) {
                    body.appendChild(metaBox);
                }
            }

            li.appendChild(rail);
            li.appendChild(body);
            listEl.appendChild(li);
        });
    }

    async function loadDrawerActivities(force = false) {
        if (activityLoading) return;
        if (activityLoaded && !activityDirty && !force) return;

        const activitiesUrl = section.getAttribute('data-activities-url') || '';
        if (!activitiesUrl.startsWith('/activities')) return;

        const loadingEl = document.getElementById('invoice_drawer_activity_loading');
        const errorEl = document.getElementById('invoice_drawer_activity_error');
        const errorMsgEl = document.getElementById('invoice_drawer_activity_error_msg');
        const contentEl = document.getElementById('invoice_drawer_activity_content');
        const refreshBtn = document.getElementById('invoice_drawer_activity_refresh_btn');

        activityLoading = true;
        setDrawerActivityInlineError('');
        if (errorEl) errorEl.classList.add('d-none');
        if (!activityLoaded && loadingEl) {
            loadingEl.classList.remove('d-none');
            if (contentEl) contentEl.classList.add('d-none');
        }
        if (refreshBtn) refreshBtn.disabled = true;

        try {
            const response = await fetch(activitiesUrl, {
                method: 'GET',
                headers: {
                    'Accept': 'application/json',
                    'X-Requested-With': 'XMLHttpRequest'
                },
                credentials: 'same-origin'
            });

            if (!response.ok) {
                throw new Error(`Unable to load activity history (HTTP ${response.status}).`);
            }

            const data = await response.json();
            if (!data || !data.success) {
                throw new Error((data && data.error) || 'Unable to load activity history.');
            }

            const activities = Array.isArray(data.activities) ? data.activities : [];
            const totalCount = activities.length;

            const tabCount = document.getElementById('invoice_drawer_activity_tab_count');
            if (tabCount) {
                tabCount.textContent = String(totalCount);
                tabCount.classList.toggle('d-none', totalCount === 0);
            }

            const titleEl = document.getElementById('invoice_drawer_summary_title');
            const countEl = document.getElementById('invoice_drawer_summary_count');
            const latestEl = document.getElementById('invoice_drawer_summary_latest');

            if (titleEl && data.resource_title) {
                titleEl.textContent = data.resource_title;
            }
            if (countEl) {
                countEl.textContent = `${totalCount} ${totalCount === 1 ? 'event' : 'events'}`;
            }
            if (latestEl) {
                latestEl.textContent = (activities[0] && (activities[0].formatted_date || activities[0].time_ago)) || 'No activity';
            }

            renderDrawerPaymentReceipts(data.payment_summary || null);
            renderDrawerActivityItems(activities);

            if (loadingEl) loadingEl.classList.add('d-none');
            if (contentEl) contentEl.classList.remove('d-none');

            activityLoaded = true;
            activityDirty = false;
        } catch (err) {
            if (loadingEl) loadingEl.classList.add('d-none');
            if (contentEl) contentEl.classList.add('d-none');
            if (errorEl) {
                if (errorMsgEl) errorMsgEl.textContent = err.message || 'Failed to load activity history.';
                errorEl.classList.remove('d-none');
            }
        } finally {
            activityLoading = false;
            if (refreshBtn) refreshBtn.disabled = false;
        }
    }

    function activateDrawerTab(tabName, options = {}) {
        const target = tabName === 'activity' ? 'activity' : 'messages';
        activeTab = target;

        if (tabMessages) {
            const isMessages = target === 'messages';
            tabMessages.classList.toggle('is-active', isMessages);
            tabMessages.setAttribute('aria-selected', isMessages ? 'true' : 'false');
        }
        if (tabActivity) {
            const isActivity = target === 'activity';
            tabActivity.classList.toggle('is-active', isActivity);
            tabActivity.setAttribute('aria-selected', isActivity ? 'true' : 'false');
        }
        if (panelMessages) {
            panelMessages.hidden = target !== 'messages';
        }
        if (panelActivity) {
            panelActivity.hidden = target !== 'activity';
        }

        if (target === 'activity') {
            section.classList.remove('is-drag-over');
            loadDrawerActivities(Boolean(options.forceRefresh));
        } else {
            if (thread) {
                scrollConversationToBottom(thread);
            }
            if (options.focusInput && textarea && !textarea.disabled) {
                window.setTimeout(() => textarea.focus(), 50);
            }
        }
    }

    function openConversationDrawer(focusInput = true, initialTab = null) {
        section.classList.add('is-open');
        section.setAttribute('aria-hidden', 'false');
        if (backdrop) {
            backdrop.classList.add('is-open');
        }
        if (openBtn) {
            openBtn.setAttribute('aria-expanded', 'true');
        }

        if (initialTab) {
            activateDrawerTab(initialTab, { focusInput });
        } else if (activeTab === 'activity') {
            loadDrawerActivities(false);
        } else {
            if (thread) {
                scrollConversationToBottom(thread);
            }
            if (focusInput) {
                window.setTimeout(() => {
                    if (textarea && !textarea.disabled) {
                        textarea.focus();
                    } else {
                        section.focus();
                    }
                }, 60);
            }
        }
    }

    function closeConversationDrawer(restoreFocus = false) {
        closeParticipantsPopover(false);
        section.classList.remove('is-open');
        section.setAttribute('aria-hidden', 'true');
        if (backdrop) {
            backdrop.classList.remove('is-open');
        }
        if (openBtn) {
            openBtn.setAttribute('aria-expanded', 'false');
            if (restoreFocus) {
                openBtn.focus();
            }
        }
        activityDirty = true;
    }

    if (section.dataset.drawerBound !== 'true') {
        section.dataset.drawerBound = 'true';

        if (participantsToggleBtn) {
            participantsToggleBtn.addEventListener('click', (e) => {
                e.preventDefault();
                e.stopPropagation();
                if (isParticipantsOpen()) {
                    closeParticipantsPopover(false);
                } else {
                    openParticipantsPopover();
                }
            });
        }

        if (participantsCloseBtn) {
            participantsCloseBtn.addEventListener('click', (e) => {
                e.preventDefault();
                closeParticipantsPopover(true);
            });
        }

        if (participantsListEl) {
            participantsListEl.addEventListener('click', async (e) => {
                const btn = e.target && e.target.closest ? e.target.closest('.invoice-participant-remove-btn') : null;
                if (!btn || participantsBusy) return;

                const removeUrl = btn.getAttribute('data-remove-url') || '';
                if (!removeUrl.startsWith('/invoices/')) return;

                e.preventDefault();
                participantsBusy = true;
                btn.disabled = true;
                setParticipantsFeedback('');

                try {
                    const response = await fetch(removeUrl, {
                        method: 'DELETE',
                        headers: {
                            'Accept': 'application/json',
                            'X-CSRF-Token': getCsrfToken(),
                            'X-Requested-With': 'XMLHttpRequest'
                        },
                        credentials: 'same-origin'
                    });
                    const payload = await response.json().catch(() => ({}));
                    if (!response.ok || !payload.ok) {
                        setParticipantsFeedback(payload.error || 'Unable to remove participant.', true);
                        btn.disabled = false;
                        return;
                    }
                    if (payload.left_conversation && typeof payload.redirect_url === 'string' && payload.redirect_url.startsWith('/')) {
                        window.location.href = payload.redirect_url;
                        return;
                    }
                    renderParticipantsPayload(payload);
                    if (payload.notice) {
                        setParticipantsFeedback(payload.notice, false);
                    }
                } catch (_err) {
                    setParticipantsFeedback('Network error while updating participants.', true);
                    btn.disabled = false;
                } finally {
                    participantsBusy = false;
                }
            });
        }

        if (addParticipantForm) {
            addParticipantForm.addEventListener('submit', async (e) => {
                e.preventDefault();
                if (participantsBusy || !addParticipantSelect) return;

                const selectedUserId = addParticipantSelect.value;
                if (!selectedUserId) {
                    setParticipantsFeedback('Please select a team member to add.', true);
                    addParticipantSelect.focus();
                    return;
                }

                participantsBusy = true;
                if (addParticipantBtn) addParticipantBtn.disabled = true;
                setParticipantsFeedback('');

                try {
                    const response = await fetch(addParticipantForm.action, {
                        method: 'POST',
                        headers: {
                            'Accept': 'application/json',
                            'Content-Type': 'application/json',
                            'X-CSRF-Token': getCsrfToken(),
                            'X-Requested-With': 'XMLHttpRequest'
                        },
                        body: JSON.stringify({
                            invoice_conversation_participant: { user_id: selectedUserId }
                        }),
                        credentials: 'same-origin'
                    });
                    const payload = await response.json().catch(() => ({}));
                    if (!response.ok || !payload.ok) {
                        setParticipantsFeedback(payload.error || 'Unable to add team member.', true);
                        return;
                    }
                    renderParticipantsPayload(payload);
                    if (payload.notice) {
                        setParticipantsFeedback(payload.notice, false);
                    }
                } catch (_err) {
                    setParticipantsFeedback('Network error while adding team member.', true);
                } finally {
                    participantsBusy = false;
                    if (addParticipantBtn) addParticipantBtn.disabled = false;
                }
            });
        }

        document.addEventListener('click', (e) => {
            if (!isParticipantsOpen()) return;
            if (participantsPopover && participantsPopover.contains(e.target)) return;
            if (participantsToggleBtn && participantsToggleBtn.contains(e.target)) return;
            closeParticipantsPopover(false);
        });

        if (tabMessages) {
            tabMessages.addEventListener('click', () => activateDrawerTab('messages', { focusInput: true }));
        }
        if (tabActivity) {
            tabActivity.addEventListener('click', () => activateDrawerTab('activity'));
        }

        [tabMessages, tabActivity].filter(Boolean).forEach((tabEl) => {
            tabEl.addEventListener('keydown', (e) => {
                if (e.key === 'ArrowRight' || e.key === 'ArrowLeft' || e.key === 'Home' || e.key === 'End') {
                    e.preventDefault();
                    const nextTab = (e.key === 'Home')
                        ? 'messages'
                        : (e.key === 'End' ? 'activity' : (activeTab === 'messages' ? 'activity' : 'messages'));
                    activateDrawerTab(nextTab);
                    const focusBtn = nextTab === 'activity' ? tabActivity : tabMessages;
                    if (focusBtn) focusBtn.focus();
                }
            });
        });

        const retryBtn = document.getElementById('invoice_drawer_activity_retry_btn');
        if (retryBtn) {
            retryBtn.addEventListener('click', () => loadDrawerActivities(true));
        }

        const refreshBtn = document.getElementById('invoice_drawer_activity_refresh_btn');
        if (refreshBtn) {
            refreshBtn.addEventListener('click', () => loadDrawerActivities(true));
        }

        if (openBtn) {
            openBtn.addEventListener('click', (e) => {
                e.preventDefault();
                if (isDrawerOpen()) {
                    closeConversationDrawer(false);
                } else {
                    openConversationDrawer(true);
                }
            });
        }

        if (closeBtn) {
            closeBtn.addEventListener('click', (e) => {
                e.preventDefault();
                closeConversationDrawer(true);
            });
        }

        if (backdrop) {
            backdrop.addEventListener('click', () => {
                closeConversationDrawer(false);
            });
        }

        document.addEventListener('keydown', (e) => {
            if (e.key === 'Escape' && document.body.contains(section) && isDrawerOpen()) {
                e.preventDefault();
                if (isParticipantsOpen()) {
                    closeParticipantsPopover(true);
                } else {
                    closeConversationDrawer(true);
                }
            }
        });

        document.addEventListener('turbo:before-cache', () => {
            closeConversationDrawer(false);
        }, { once: true });

        // Auto-open when arriving via notification deep-link or query param
        const params = new URLSearchParams(window.location.search);
        const requestedTab = params.get('tab') === 'activity' || window.location.hash === '#invoice_activity_tab'
            ? 'activity'
            : 'messages';
        if (
            window.location.hash === '#invoice_conversation_section' ||
            window.location.hash === '#invoice_activity_tab' ||
            params.get('open_conversation') === 'true'
        ) {
            openConversationDrawer(true, requestedTab);
        }
    }

    if (thread && !thread.dataset.scrollInitialized) {
        thread.dataset.scrollInitialized = 'true';
        const initialItems = thread.querySelectorAll('.invoice-message-item');
        if (initialItems.length > 0) {
            syncConversationGrouping(thread);
            scrollConversationToBottom(thread);
        }

        const observer = new MutationObserver((mutations) => {
            const addedMessage = mutations.some((m) =>
                Array.from(m.addedNodes).some(
                    (node) => node.nodeType === 1 && node.classList.contains('invoice-message-item')
                )
            );
            if (addedMessage) {
                const emptyEl = document.getElementById('invoice_conversation_empty');
                if (emptyEl) emptyEl.remove();
                syncConversationGrouping(thread);
                syncConversationCountBadges(thread.querySelectorAll('.invoice-message-item').length);
                scrollConversationToBottom(thread);
            }
        });
        observer.observe(thread, { childList: true });
    }

    const form = document.getElementById('invoice_message_form');
    if (!form || form.dataset.conversationBound === 'true') return;
    form.dataset.conversationBound = 'true';

    const charCount = document.getElementById('invoice_message_char_count');
    const errorBox = document.getElementById('invoice_message_error');
    const submitBtn = document.getElementById('invoice_message_submit_btn');
    const attachBtn = document.getElementById('invoice_message_attach_btn');
    const fileInput = document.getElementById('invoice_message_attachments');
    const stagedContainer = document.getElementById('invoice_message_staged_files');
    if (!textarea || !submitBtn) return;

    const maxLen = parseInt((charCount && charCount.dataset.maxLength) || textarea.getAttribute('maxlength') || '2000', 10);
    const maxFiles = parseInt((fileInput && fileInput.dataset.maxFiles) || '5', 10);
    const maxBytes = parseInt((fileInput && fileInput.dataset.maxBytes) || String(10 * 1024 * 1024), 10);
    let isSubmitting = false;
    let stagedFiles = [];
    let stagedSeq = 0;

    function autoResizeTextarea() {
        textarea.style.height = 'auto';
        const nextHeight = Math.min(Math.max(textarea.scrollHeight, 36), 120);
        textarea.style.height = nextHeight + 'px';
    }

    function showError(msg) {
        if (!errorBox) return;
        if (msg) {
            errorBox.textContent = msg;
            errorBox.classList.remove('d-none');
            textarea.classList.add('is-invalid');
        } else {
            errorBox.textContent = '';
            errorBox.classList.add('d-none');
            textarea.classList.remove('is-invalid');
        }
    }

    function clearStagedFiles() {
        stagedFiles.forEach((entry) => {
            if (entry.previewUrl) {
                URL.revokeObjectURL(entry.previewUrl);
            }
        });
        stagedFiles = [];
        if (fileInput) {
            fileInput.value = '';
        }
        renderStagedFiles();
    }

    function removeStagedFile(entryId) {
        const idx = stagedFiles.findIndex((item) => item.id === entryId);
        if (idx === -1) return;
        const [removed] = stagedFiles.splice(idx, 1);
        if (removed && removed.previewUrl) {
            URL.revokeObjectURL(removed.previewUrl);
        }
        renderStagedFiles();
        syncComposerState();
    }

    function renderStagedFiles() {
        if (!stagedContainer) return;
        stagedContainer.replaceChildren();

        if (stagedFiles.length === 0) {
            stagedContainer.classList.add('d-none');
            return;
        }

        stagedContainer.classList.remove('d-none');
        stagedFiles.forEach((entry) => {
            const chip = document.createElement('div');
            chip.className = 'invoice-staged-chip' + (entry.previewUrl ? ' is-image' : '');

            if (entry.previewUrl) {
                const img = document.createElement('img');
                img.src = entry.previewUrl;
                img.alt = entry.file.name;
                img.className = 'invoice-staged-thumb';
                img.title = `${entry.file.name} (${formatFileBytes(entry.file.size)})`;
                chip.appendChild(img);
            } else {
                const ext = getFileExtension(entry.file.name).replace('.', '').toUpperCase() || 'FILE';
                const extBadge = document.createElement('span');
                extBadge.className = 'invoice-staged-ext';
                extBadge.textContent = ext;

                const meta = document.createElement('div');
                meta.className = 'invoice-staged-meta';

                const nameSpan = document.createElement('span');
                nameSpan.className = 'invoice-staged-name';
                nameSpan.textContent = entry.file.name;
                nameSpan.title = entry.file.name;

                const sizeSpan = document.createElement('span');
                sizeSpan.className = 'invoice-staged-size';
                sizeSpan.textContent = formatFileBytes(entry.file.size);

                meta.appendChild(nameSpan);
                meta.appendChild(sizeSpan);
                chip.appendChild(extBadge);
                chip.appendChild(meta);
            }

            const removeBtn = document.createElement('button');
            removeBtn.type = 'button';
            removeBtn.className = 'invoice-staged-remove-btn';
            removeBtn.setAttribute('aria-label', `Remove ${entry.file.name}`);
            removeBtn.title = 'Remove';
            removeBtn.textContent = '×';
            removeBtn.addEventListener('click', () => removeStagedFile(entry.id));

            chip.appendChild(removeBtn);
            stagedContainer.appendChild(chip);
        });
    }

    function stageIncomingFiles(fileList) {
        const files = Array.from(fileList || []);
        if (files.length === 0) return;

        let validationError = '';
        for (const file of files) {
            if (stagedFiles.length >= maxFiles) {
                validationError = `You can attach up to ${maxFiles} files per message.`;
                break;
            }

            const ext = getFileExtension(file.name);
            if (!ALLOWED_ATTACHMENT_EXTENSIONS.has(ext)) {
                validationError = `${file.name}: unsupported file type. Allowed: PDF, JPG, PNG, WebP, GIF, CSV, TXT.`;
                continue;
            }

            if (file.size <= 0) {
                validationError = `${file.name}: file is empty.`;
                continue;
            }

            if (file.size > maxBytes) {
                const maxMb = Math.round(maxBytes / (1024 * 1024));
                validationError = `${file.name}: exceeds the ${maxMb} MB file size limit.`;
                continue;
            }

            const isPreviewableImage = PREVIEWABLE_IMAGE_EXTENSIONS.has(ext) &&
                String(file.type || '').startsWith('image/');
            const previewUrl = isPreviewableImage ? URL.createObjectURL(file) : null;

            stagedFiles.push({
                id: ++stagedSeq,
                file,
                previewUrl
            });
        }

        renderStagedFiles();
        showError(validationError);
        syncComposerState();
    }

    function syncComposerState() {
        const len = textarea.value.length;
        const trimmedLen = textarea.value.trim().length;
        const hasContent = trimmedLen > 0 || stagedFiles.length > 0;
        if (charCount) {
            const nearLimit = len >= Math.floor(maxLen * 0.9);
            charCount.textContent = `${len} / ${maxLen}`;
            charCount.classList.toggle('d-none', !nearLimit);
            charCount.classList.toggle('is-near-limit', len >= Math.floor(maxLen * 0.95));
        }
        submitBtn.disabled = isSubmitting || !hasContent || len > maxLen;
        submitBtn.classList.toggle('is-sending', isSubmitting);
        if (attachBtn) {
            attachBtn.disabled = isSubmitting || stagedFiles.length >= maxFiles;
        }
    }

    if (attachBtn && fileInput) {
        attachBtn.addEventListener('click', (e) => {
            e.preventDefault();
            if (!isSubmitting) {
                fileInput.click();
            }
        });

        fileInput.addEventListener('change', () => {
            if (fileInput.files && fileInput.files.length > 0) {
                stageIncomingFiles(fileInput.files);
                fileInput.value = '';
            }
        });
    }

    // Clipboard image paste support (Messenger-style screenshot paste)
    textarea.addEventListener('paste', (e) => {
        const items = e.clipboardData && e.clipboardData.items ? Array.from(e.clipboardData.items) : [];
        const pastedFiles = [];
        items.forEach((item) => {
            if (item.kind === 'file') {
                const file = item.getAsFile();
                if (file) pastedFiles.push(file);
            }
        });
        if (pastedFiles.length > 0) {
            e.preventDefault();
            stageIncomingFiles(pastedFiles);
        }
    });

    // Drag-and-drop file staging anywhere on the conversation drawer (Messages tab only)
    let dragDepth = 0;
    section.addEventListener('dragenter', (e) => {
        if (activeTab !== 'messages') return;
        if (!e.dataTransfer || !Array.from(e.dataTransfer.types || []).includes('Files')) return;
        e.preventDefault();
        dragDepth += 1;
        section.classList.add('is-drag-over');
    });
    section.addEventListener('dragover', (e) => {
        if (activeTab !== 'messages') return;
        if (!e.dataTransfer || !Array.from(e.dataTransfer.types || []).includes('Files')) return;
        e.preventDefault();
        e.dataTransfer.dropEffect = 'copy';
    });
    section.addEventListener('dragleave', () => {
        if (activeTab !== 'messages') return;
        dragDepth = Math.max(0, dragDepth - 1);
        if (dragDepth === 0) {
            section.classList.remove('is-drag-over');
        }
    });
    section.addEventListener('drop', (e) => {
        if (activeTab !== 'messages') return;
        if (!e.dataTransfer || !e.dataTransfer.files || e.dataTransfer.files.length === 0) return;
        e.preventDefault();
        dragDepth = 0;
        section.classList.remove('is-drag-over');
        stageIncomingFiles(e.dataTransfer.files);
    });

    document.addEventListener('turbo:before-cache', () => {
        clearStagedFiles();
    }, { once: true });

    textarea.addEventListener('input', () => {
        if (errorBox && !errorBox.classList.contains('d-none')) {
            showError('');
        }
        autoResizeTextarea();
        syncComposerState();
    });

    textarea.addEventListener('keydown', (e) => {
        if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) {
            e.preventDefault();
            if (!submitBtn.disabled) {
                form.requestSubmit ? form.requestSubmit() : form.dispatchEvent(new Event('submit', { cancelable: true }));
            }
        }
    });

    form.addEventListener('submit', async (e) => {
        e.preventDefault();
        if (isSubmitting) return;

        const trimmed = textarea.value.trim();
        if (!trimmed && stagedFiles.length === 0) {
            showError('Message cannot be blank.');
            syncComposerState();
            return;
        }
        if (textarea.value.length > maxLen) {
            showError(`Message cannot exceed ${maxLen} characters.`);
            syncComposerState();
            return;
        }

        showError('');
        isSubmitting = true;
        syncComposerState();

        const csrfInput = form.querySelector('input[name="authenticity_token"]');
        const csrfMeta = document.querySelector('meta[name="csrf-token"]');
        const csrfToken = (csrfInput && csrfInput.value) || (csrfMeta && csrfMeta.getAttribute('content')) || '';

        const formData = new FormData();
        if (csrfToken) {
            formData.append('authenticity_token', csrfToken);
        }
        formData.append('invoice_message[body]', textarea.value);
        stagedFiles.forEach((entry) => {
            formData.append('invoice_message[attachments][]', entry.file, entry.file.name);
        });

        try {
            const response = await fetch(form.action, {
                method: 'POST',
                headers: {
                    'Accept': 'application/json',
                    'X-CSRF-Token': csrfToken,
                    'X-Requested-With': 'XMLHttpRequest'
                },
                body: formData,
                credentials: 'same-origin'
            });

            const payload = await response.json().catch(() => ({}));

            if (!response.ok || !payload.ok) {
                showError(payload.error || 'Unable to send message. Please try again.');
                return;
            }

            if (payload.message && thread) {
                const emptyEl = document.getElementById('invoice_conversation_empty');
                if (emptyEl) emptyEl.remove();

                const existing = document.getElementById('invoice_message_' + payload.message.id);
                if (!existing) {
                    thread.appendChild(buildInvoiceMessageElement(payload.message, thread));
                }
                syncConversationGrouping(thread);
                scrollConversationToBottom(thread);
            }

            if (typeof payload.count === 'number') {
                syncConversationCountBadges(payload.count);
            } else if (thread) {
                syncConversationCountBadges(thread.querySelectorAll('.invoice-message-item').length);
            }

            textarea.value = '';
            clearStagedFiles();
            autoResizeTextarea();
            textarea.focus();
        } catch (_err) {
            showError('Network error while sending message. Please try again.');
        } finally {
            isSubmitting = false;
            syncComposerState();
        }
    });

    autoResizeTextarea();
    syncComposerState();
}
