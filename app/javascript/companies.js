import { handleAvatarSelection, clearAvatarSelection } from './avatar_cropper';
import { hideSkeleton } from './skeleton_loader';

(function() {
    const EMAIL_REGEX = /^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$/;
    const WEBSITE_REGEX = /^(https?:\/\/)?([a-zA-Z0-9-]+\.)+[a-zA-Z]{2,}(:\d+)?(\/[^\s]*)?$/i;

    let initialFields = {};
    let initialAvatarState = { hasAvatar: false, src: '' };
    let companyAvatarDirty = false;
    let isCompanySubmitting = false;

    function getCompanyForm() {
        return document.getElementById('company-form');
    }

    function setCompanyFieldError(inputEl, errorElId, message) {
        const errorEl = document.getElementById(errorElId);
        if (inputEl) {
            inputEl.classList.add('is-invalid');
            inputEl.setAttribute('aria-invalid', 'true');
        }
        if (errorEl) {
            errorEl.textContent = message;
            errorEl.style.display = 'block';
        }
    }

    function clearCompanyFieldError(inputEl, errorElId) {
        const errorEl = document.getElementById(errorElId);
        if (inputEl) {
            inputEl.classList.remove('is-invalid');
            inputEl.setAttribute('aria-invalid', 'false');
        }
        if (errorEl) {
            errorEl.textContent = '';
            errorEl.style.display = 'none';
        }
    }

    function clearAllCompanyErrors() {
        clearCompanyFieldError(document.getElementById('company_name'), 'company_name_error');
        clearCompanyFieldError(document.getElementById('company_website'), 'company_website_error');
        clearCompanyFieldError(document.getElementById('company_email_address'), 'company_email_address_error');
        clearCompanyFieldError(document.getElementById('company_gln'), 'company_gln_error');
        const avatarErr = document.getElementById('avatar_error_msg');
        if (avatarErr) {
            avatarErr.textContent = '';
            avatarErr.style.display = 'none';
        }
    }

    function hasVisibleCompanyErrors() {
        const form = getCompanyForm();
        if (!form) return false;
        return Array.from(form.querySelectorAll('.co-field-error')).some((el) => {
            return el.style.display !== 'none' && el.textContent.trim().length > 0;
        });
    }

    function validateCompanyName() {
        const input = document.getElementById('company_name');
        if (!input) return true;
        if (!input.value.trim()) {
            setCompanyFieldError(input, 'company_name_error', 'Please enter your company name.');
            return false;
        }
        clearCompanyFieldError(input, 'company_name_error');
        return true;
    }

    function validateCompanyWebsite() {
        const input = document.getElementById('company_website');
        if (!input) return true;
        const val = input.value.trim();
        if (!val) {
            clearCompanyFieldError(input, 'company_website_error');
            return true;
        }
        if (/^javascript:/i.test(val) || !WEBSITE_REGEX.test(val)) {
            setCompanyFieldError(input, 'company_website_error', 'Please enter a valid website (e.g., https://example.com).');
            return false;
        }
        clearCompanyFieldError(input, 'company_website_error');
        return true;
    }

    function validateCompanyEmail() {
        const input = document.getElementById('company_email_address');
        if (!input) return true;
        const val = input.value.trim();
        if (!val) {
            clearCompanyFieldError(input, 'company_email_address_error');
            return true;
        }
        if (!EMAIL_REGEX.test(val)) {
            setCompanyFieldError(input, 'company_email_address_error', 'Please enter a valid company email address.');
            return false;
        }
        clearCompanyFieldError(input, 'company_email_address_error');
        return true;
    }

    function validateCompanyGln() {
        const input = document.getElementById('company_gln');
        if (!input) return true;
        const val = input.value.trim();
        if (!val) {
            clearCompanyFieldError(input, 'company_gln_error');
            return true;
        }
        if (!/^\d{1,20}$/.test(val)) {
            setCompanyFieldError(input, 'company_gln_error', 'GLN should contain digits only.');
            return false;
        }
        clearCompanyFieldError(input, 'company_gln_error');
        return true;
    }

    function validateAllCompanyFields() {
        const checks = [
            { valid: validateCompanyName(), el: document.getElementById('company_name') },
            { valid: validateCompanyWebsite(), el: document.getElementById('company_website') },
            { valid: validateCompanyEmail(), el: document.getElementById('company_email_address') },
            { valid: validateCompanyGln(), el: document.getElementById('company_gln') }
        ];
        const firstInvalid = checks.find((c) => !c.valid);
        if (firstInvalid && firstInvalid.el) {
            firstInvalid.el.focus();
            return false;
        }
        return true;
    }

    function trackedControls(form) {
        return Array.from(form.querySelectorAll('input[name^="company["], select[name^="company["], textarea[name^="company["]'))
            .filter((el) => el.type !== 'file' && el.type !== 'hidden');
    }

    function captureCompanyBaseline(form) {
        initialFields = {};
        trackedControls(form).forEach((el) => {
            initialFields[el.name] = el.value;
        });

        const preview = document.getElementById('image-preview');
        const removeInput = document.getElementById('remove_company_image_input');
        const fileInput = document.getElementById('profile_image_input');
        if (fileInput) clearAvatarSelection(fileInput);
        if (removeInput) removeInput.value = '0';

        const defaultSrc = preview ? (preview.dataset.defaultSrc || preview.getAttribute('src') || '') : '';
        const styleAttr = preview ? (preview.getAttribute('style') || '') : '';
        const hasAvatar = Boolean(preview && defaultSrc && !styleAttr.includes('display: none'));
        initialAvatarState = { hasAvatar, src: defaultSrc };
        companyAvatarDirty = false;
        isCompanySubmitting = false;

        updateRemoveLogoVisibility(hasAvatar);
    }

    function isCompanyDirty() {
        const form = getCompanyForm();
        if (!form || isCompanySubmitting) return false;

        const fileInput = document.getElementById('profile_image_input');
        if ((fileInput && fileInput.files && fileInput.files.length > 0) || companyAvatarDirty) {
            return true;
        }

        const removeInput = document.getElementById('remove_company_image_input');
        if (removeInput && removeInput.value === '1' && initialAvatarState.hasAvatar) {
            return true;
        }

        return trackedControls(form).some((el) => {
            return Object.prototype.hasOwnProperty.call(initialFields, el.name) && el.value !== initialFields[el.name];
        });
    }

    function updateRemoveLogoVisibility(show) {
        const btn = document.getElementById('remove_company_image_btn');
        if (btn) btn.classList.toggle('d-none', !show);
    }

    function syncCompanySaveState() {
        const form = getCompanyForm();
        if (!form) return;

        const dirty = isCompanyDirty();
        const saveBar = document.getElementById('company_save_bar');
        const statusEl = document.getElementById('company_save_status');
        const discardBtn = document.getElementById('discard-company-btn');

        if (saveBar) saveBar.classList.toggle('is-dirty', dirty);
        if (discardBtn) discardBtn.classList.toggle('d-none', !dirty);

        if (statusEl) {
            if (hasVisibleCompanyErrors()) {
                statusEl.textContent = 'Review highlighted fields';
            } else if (dirty) {
                statusEl.textContent = 'Unsaved changes';
            } else {
                statusEl.textContent = 'All changes saved';
            }
        }
    }

    function handleRemoveCompanyLogo() {
        const fileInput = document.getElementById('profile_image_input');
        const previewEl = document.getElementById('image-preview');
        const initialsEl = document.getElementById('initials-preview');
        const removeInput = document.getElementById('remove_company_image_input');
        const errorEl = document.getElementById('avatar_error_msg');

        if (fileInput) clearAvatarSelection(fileInput);
        if (previewEl) {
            previewEl.setAttribute('src', '');
            previewEl.setAttribute('style', 'display: none !important;');
        }
        if (initialsEl) {
            initialsEl.removeAttribute('style');
        }
        if (removeInput) {
            removeInput.value = initialAvatarState.hasAvatar ? '1' : '0';
        }
        if (errorEl) {
            errorEl.textContent = '';
            errorEl.style.display = 'none';
        }
        companyAvatarDirty = false;
        updateRemoveLogoVisibility(false);
        syncCompanySaveState();
    }

    function updateLabel(selectId, labelId, defaultText) {
        var $select = $(selectId);
        var $label = $(labelId);
        if (!$select.length || !$label.length) return;

        var selectedVal = $select.val();
        var selectedText = $select.find('option:selected').text().trim();
        if (selectedVal && selectedText) {
            $label.text(selectedText + ' Number');
        } else {
            $label.text(defaultText);
        }
    }

    function updateDynamicIdLabels() {
        updateLabel('#company_id_type', '#company_id_number_label', 'Company ID Number');
        updateLabel('#tax_id_type', '#tax_id_number_label', 'Tax ID Number');
    }

    function discardCompanyChanges() {
        const form = getCompanyForm();
        if (!form) return;

        form.reset();

        trackedControls(form).forEach((el) => {
            if (Object.prototype.hasOwnProperty.call(initialFields, el.name)) {
                el.value = initialFields[el.name];
            }
        });

        const fileInput = document.getElementById('profile_image_input');
        if (fileInput) clearAvatarSelection(fileInput);

        const removeInput = document.getElementById('remove_company_image_input');
        if (removeInput) removeInput.value = '0';

        const previewEl = document.getElementById('image-preview');
        const initialsEl = document.getElementById('initials-preview');
        if (previewEl) {
            if (initialAvatarState.hasAvatar) {
                previewEl.setAttribute('src', initialAvatarState.src);
                previewEl.removeAttribute('style');
                if (initialsEl) initialsEl.setAttribute('style', 'display: none !important;');
            } else {
                previewEl.setAttribute('src', '');
                previewEl.setAttribute('style', 'display: none !important;');
                if (initialsEl) initialsEl.removeAttribute('style');
            }
        }

        companyAvatarDirty = false;
        isCompanySubmitting = false;
        updateRemoveLogoVisibility(initialAvatarState.hasAvatar);
        updateDynamicIdLabels();
        clearAllCompanyErrors();
        syncCompanySaveState();
        updateMapSummaryFromInputs();
    }

    function updateMapSummaryFromInputs() {
        const addrInput = document.getElementById('company_address');
        const countryInput = document.getElementById('company_country');
        const locSpan = document.getElementById('company_location_text');
        if (!locSpan || (!addrInput && !countryInput)) return;

        const parts = [
            addrInput ? addrInput.value.trim() : '',
            countryInput ? countryInput.value.trim() : ''
        ].filter(Boolean);
        locSpan.textContent = parts.length > 0 ? parts.join(', ') : 'N/A';
        // Unobtrusive role selector auto-submit in Team Members section
        $(document).off('change.coRoleSelect', '.co-role-select').on('change.coRoleSelect', '.co-role-select', function () {
            const form = this.form;
            if (form) {
                form.requestSubmit ? form.requestSubmit() : form.submit();
            }
        });

        renderCompanyMap();
    }

    function renderCompanyMap() {
        const locEl = document.getElementById('company_location_text');
        const mapFrame = document.getElementById('map-frame');
        const errorBox = document.getElementById('map-error');

        if (!mapFrame || !locEl) return;

        const rawAddress = locEl.textContent.trim();
        if (!rawAddress || rawAddress === 'N/A' || rawAddress === 'None') {
            if (errorBox) {
                errorBox.textContent = 'No company address provided.';
                errorBox.style.display = 'block';
            }
            mapFrame.style.display = 'none';
            return;
        }

        let address = rawAddress.replace(/^(unit\s*\d+|[A-Za-z]+\s*\d+|\d+[A-Za-z]?|\w+\s*\d+)\s+/i, '').trim();
        address = address.replace(/^\d+\s+/i, '').trim();

        const parts = address.split(',').map((p) => p.trim()).filter(Boolean);
        const fallbackLevels = [];

        if (address) fallbackLevels.push(address);
        if (parts.length >= 3) fallbackLevels.push(parts.slice(1).join(', '));
        if (parts.length >= 3) fallbackLevels.push(parts.slice(-2).join(', '));
        if (parts.length > 0) fallbackLevels.push(parts[parts.length - 1]);

        function tryGeocode(level) {
            if (level >= fallbackLevels.length) {
                if (errorBox) {
                    errorBox.textContent = 'Address not found on map.';
                    errorBox.style.display = 'block';
                }
                mapFrame.style.display = 'none';
                return;
            }

            const query = fallbackLevels[level];
            $.getJSON('https://nominatim.openstreetmap.org/search?format=json&limit=1&q=' + encodeURIComponent(query))
                .done(function (data) {
                    if (data && data.length > 0) {
                        const lat = parseFloat(data[0].lat);
                        const lon = parseFloat(data[0].lon);
                        const bbox = (lon - 0.01) + ',' + (lat - 0.01) + ',' + (lon + 0.01) + ',' + (lat + 0.01);
                        const mapSrc = 'https://www.openstreetmap.org/export/embed.html?bbox=' +
                            bbox + '&layer=mapnik&marker=' + lat + ',' + lon;
                        mapFrame.setAttribute('src', mapSrc);
                        mapFrame.style.display = 'block';
                        if (errorBox) errorBox.style.display = 'none';
                    } else {
                        tryGeocode(level + 1);
                    }
                })
                .fail(function () {
                    tryGeocode(level + 1);
                });
        }

        tryGeocode(0);
    }

    function initCompanyPage() {
        if (!window.location.pathname.includes('/companies')) {
            return;
        }

        hideSkeleton('companies_skeleton', 'companies_content');
        hideSkeleton('company_show_skeleton', 'company_show_content');

        const form = getCompanyForm();
        if (form) {
            const currentPath = window.location.pathname;
            const formAction = form.getAttribute('action');
            if (formAction && !formAction.includes(currentPath) && currentPath !== '/companies') {
                form.setAttribute('action', currentPath);
            }

            captureCompanyBaseline(form);
            updateDynamicIdLabels();
            syncCompanySaveState();

            const submitBtns = document.querySelectorAll('.update-company-btn, #update-company-btn, #update-company-btn-top');
            submitBtns.forEach((btn) => { btn.disabled = false; });

            $(form).off('submit.companySubmit').on('submit.companySubmit', function(e) {
                if (!validateAllCompanyFields()) {
                    e.preventDefault();
                    isCompanySubmitting = false;
                    syncCompanySaveState();
                    return false;
                }
                isCompanySubmitting = true;
                submitBtns.forEach((btn) => {
                    btn.disabled = true;
                    const labelSpan = btn.querySelector('span');
                    if (labelSpan) {
                        labelSpan.textContent = 'Saving...';
                    } else {
                        btn.textContent = 'Saving...';
                    }
                });
                return true;
            });

            $(form).off('input.companyDirty change.companyDirty', 'input, select, textarea')
                   .on('input.companyDirty change.companyDirty', 'input, select, textarea', function () {
                       if (this.id === 'company_id_type' || this.id === 'tax_id_type') {
                           updateDynamicIdLabels();
                       }
                       if (this.id === 'company_name' && this.classList.contains('is-invalid')) {
                           validateCompanyName();
                       } else if (this.id === 'company_website' && this.classList.contains('is-invalid')) {
                           validateCompanyWebsite();
                       } else if (this.id === 'company_email_address' && this.classList.contains('is-invalid')) {
                           validateCompanyEmail();
                       } else if (this.id === 'company_gln' && this.classList.contains('is-invalid')) {
                           validateCompanyGln();
                       }
                       syncCompanySaveState();
                   });

            $(form).off('blur.companyVal', '#company_name').on('blur.companyVal', '#company_name', function() {
                validateCompanyName();
                syncCompanySaveState();
            });
            $(form).off('blur.companyVal', '#company_website').on('blur.companyVal', '#company_website', function() {
                validateCompanyWebsite();
                syncCompanySaveState();
            });
            $(form).off('blur.companyVal', '#company_email_address').on('blur.companyVal', '#company_email_address', function() {
                validateCompanyEmail();
                syncCompanySaveState();
            });
            $(form).off('blur.companyVal', '#company_gln').on('blur.companyVal', '#company_gln', function() {
                validateCompanyGln();
                syncCompanySaveState();
            });
            $(form).off('blur.companyMap change.companyMap', '#company_address, #company_country')
                   .on('blur.companyMap change.companyMap', '#company_address, #company_country', function() {
                       updateMapSummaryFromInputs();
                   });

            $('#discard-company-btn').off('click.companyDiscard').on('click.companyDiscard', function () {
                discardCompanyChanges();
            });

            $('#remove_company_image_btn').off('click.companyRemoveLogo').on('click.companyRemoveLogo', function () {
                handleRemoveCompanyLogo();
            });
        }

        const $imagePreview = $('#image-preview');
        const $fileInput = $('#profile_image_input');
        const $imagePreviewWrapper = $('#image-preview-wrapper');
        const $avatarError = $('#avatar_error_msg');

        if ($imagePreviewWrapper.length > 0) {
            $imagePreviewWrapper.off('click.companyImg').on('click.companyImg', function (e) {
                if ($(e.target).is($fileInput) || $(e.target).closest('label').length > 0) {
                    return;
                }
                $fileInput.trigger('click');
            });

            $imagePreviewWrapper.off('keydown.companyImg').on('keydown.companyImg', function (e) {
                if (e.key === 'Enter' || e.key === ' ') {
                    e.preventDefault();
                    $fileInput.trigger('click');
                }
            });
        }

        if ($fileInput.length > 0) {
            $fileInput.off('click.companyInput').on('click.companyInput', function (e) {
                e.stopPropagation();
            });

            $fileInput.off('change.companyInput').on('change.companyInput', function () {
                handleAvatarSelection(this, {
                    title: 'Adjust Company Logo',
                    subtitle: 'Drag to reposition. Scroll, pinch, or use the slider to zoom. The circle shows exactly what will be visible.',
                    applyLabel: 'Apply',
                    onError: function (message) {
                        if ($avatarError.length) {
                            $avatarError.text(message).show();
                        }
                        syncCompanySaveState();
                    },
                    onApply: function (file, previewUrl) {
                        $avatarError.text('').hide();
                        $imagePreview.attr('src', previewUrl).removeAttr('style');
                        $('#initials-preview').attr('style', 'display: none !important;');
                        const removeInput = document.getElementById('remove_company_image_input');
                        if (removeInput) removeInput.value = '0';
                        companyAvatarDirty = true;
                        updateRemoveLogoVisibility(true);
                        syncCompanySaveState();
                    }
                });
            });
        }

        // Visitor page interactions
        $('#recommend-btn').off('click.companyRec').on('click.companyRec', function (e) {
            e.preventDefault();
            if (typeof showFlashMessage === 'function') {
                showFlashMessage("You are currently in visitor view and can't write a recommendation for your own company.", 'danger');
            }
        });

        $('#share-company-btn').off('click.shareComp').on('click.shareComp', function (e) {
            e.preventDefault();
            const url = window.location.href;
            const btn = this;
            const labelSpan = btn.querySelector('span');
            if (navigator && navigator.clipboard) {
                navigator.clipboard.writeText(url).then(function() {
                    if (labelSpan) {
                        const originalText = labelSpan.textContent;
                        labelSpan.textContent = 'Copied link';
                        setTimeout(function() {
                            labelSpan.textContent = originalText;
                        }, 2000);
                    }
                });
            }
        });

        // Unobtrusive role selector auto-submit in Team Members section
        $(document).off('change.coRoleSelect', '.co-role-select').on('change.coRoleSelect', '.co-role-select', function () {
            const form = this.form;
            if (form) {
                form.requestSubmit ? form.requestSubmit() : form.submit();
            }
        });

        renderCompanyMap();
    }

    document.addEventListener('turbo:load', initCompanyPage);
    document.addEventListener('DOMContentLoaded', initCompanyPage);
    document.addEventListener('turbo:render', initCompanyPage);
    if (document.readyState !== 'loading') {
        initCompanyPage();
    }
})();
