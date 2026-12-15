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
    const primaryLabel = companyName || authorName || 'User';

    const article = document.createElement('article');
    article.className = 'invoice-message-item ' + (isOwn ? 'is-own' : 'is-counterparty') + ' is-group-last';
    article.id = 'invoice_message_' + msg.id;
    article.setAttribute('data-message-id', String(msg.id));
    article.setAttribute('data-sender-role', msg.sender_role || 'sender');
    article.setAttribute('data-author-key', (isOwn ? 'own:' : 'other:') + primaryLabel);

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
}

function initInvoiceConversation() {
    const section = document.getElementById('invoice_conversation_section');
    if (!section) return;

    const backdrop = document.getElementById('invoice_conversation_backdrop');
    const openBtn = document.getElementById('open_invoice_conversation_btn');
    const closeBtn = document.getElementById('close_invoice_conversation_btn');
    const thread = document.getElementById('invoice_messages_list');
    const textarea = document.getElementById('invoice_message_body');

    function isDrawerOpen() {
        return section.classList.contains('is-open');
    }

    function openConversationDrawer(focusInput = true) {
        section.classList.add('is-open');
        section.setAttribute('aria-hidden', 'false');
        if (backdrop) {
            backdrop.classList.add('is-open');
        }
        if (openBtn) {
            openBtn.setAttribute('aria-expanded', 'true');
        }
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

    function closeConversationDrawer(restoreFocus = false) {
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
    }

    if (section.dataset.drawerBound !== 'true') {
        section.dataset.drawerBound = 'true';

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
                closeConversationDrawer(true);
            }
        });

        document.addEventListener('turbo:before-cache', () => {
            closeConversationDrawer(false);
        }, { once: true });

        // Auto-open when arriving via notification deep-link (#invoice_conversation_section)
        const params = new URLSearchParams(window.location.search);
        if (window.location.hash === '#invoice_conversation_section' || params.get('open_conversation') === 'true') {
            openConversationDrawer(true);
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

    // Drag-and-drop file staging anywhere on the conversation drawer
    let dragDepth = 0;
    section.addEventListener('dragenter', (e) => {
        if (!e.dataTransfer || !Array.from(e.dataTransfer.types || []).includes('Files')) return;
        e.preventDefault();
        dragDepth += 1;
        section.classList.add('is-drag-over');
    });
    section.addEventListener('dragover', (e) => {
        if (!e.dataTransfer || !Array.from(e.dataTransfer.types || []).includes('Files')) return;
        e.preventDefault();
        e.dataTransfer.dropEffect = 'copy';
    });
    section.addEventListener('dragleave', () => {
        dragDepth = Math.max(0, dragDepth - 1);
        if (dragDepth === 0) {
            section.classList.remove('is-drag-over');
        }
    });
    section.addEventListener('drop', (e) => {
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
