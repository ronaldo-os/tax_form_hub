import { handleAvatarSelection, clearAvatarSelection } from './avatar_cropper';
import { hideSkeleton } from './skeleton_loader';

(function() {
    const EMAIL_REGEX = /^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$/;
    const COMMON_PASSWORDS = new Set([
        'password', 'password123', 'password123!',
        'welcome', 'welcome123', 'welcome123!',
        'admin', 'admin123', 'admin123!',
        'qwerty', '123456789', '1234567890', 'letmein123'
    ]);

    let initialProfileState = {
        email: '',
        currency: '',
        avatarSrc: '',
        hasAvatar: false
    };
    window._profileAvatarDirty = false;
    window.isProfileSubmitting = false;

    function getForm() {
        return document.getElementById('edit_profile_form') || document.querySelector('.profile-edit-sheet form');
    }

    function setFieldError(inputEl, errorElId, message) {
        const errorEl = document.getElementById(errorElId);
        if (inputEl) {
            inputEl.classList.add('is-invalid');
            inputEl.setAttribute('aria-invalid', 'true');
            const group = inputEl.closest('.pe-password-group');
            if (group) group.classList.add('is-invalid');
        }
        if (errorEl) {
            errorEl.textContent = message;
            errorEl.style.display = 'block';
        }
    }

    function clearFieldError(inputEl, errorElId) {
        const errorEl = document.getElementById(errorElId);
        if (inputEl) {
            inputEl.classList.remove('is-invalid');
            inputEl.setAttribute('aria-invalid', 'false');
            const group = inputEl.closest('.pe-password-group');
            if (group) group.classList.remove('is-invalid');
        }
        if (errorEl) {
            errorEl.textContent = '';
            errorEl.style.display = 'none';
        }
    }

    function clearAllFieldErrors() {
        clearFieldError(document.getElementById('user_email'), 'user_email_error');
        clearFieldError(document.getElementById('user_currency_select'), 'user_currency_error');
        clearFieldError(document.getElementById('password'), 'password_error');
        clearFieldError(document.getElementById('password_confirmation'), 'password_confirmation_error');
        clearFieldError(document.getElementById('current_password'), 'current_password_error');

        const avatarErr = document.getElementById('avatar_error_msg');
        if (avatarErr) {
            avatarErr.textContent = '';
            avatarErr.style.display = 'none';
        }
    }

    function hasVisibleErrors() {
        const form = getForm();
        if (!form) return false;
        return Array.from(form.querySelectorAll('.pe-field-error')).some((el) => {
            return el.style.display !== 'none' && el.textContent.trim().length > 0;
        });
    }

    function validateEmailField() {
        const emailInput = document.getElementById('user_email');
        if (!emailInput) return true;

        const val = (emailInput.value || '').trim();
        if (!val) {
            setFieldError(emailInput, 'user_email_error', 'Please enter your email address.');
            return false;
        }
        if (!EMAIL_REGEX.test(val)) {
            setFieldError(emailInput, 'user_email_error', 'Please enter a valid email address.');
            return false;
        }

        clearFieldError(emailInput, 'user_email_error');
        return true;
    }

    function validateNewPasswordField() {
        const passwordInput = document.getElementById('password');
        if (!passwordInput) return true;

        const val = passwordInput.value || '';
        if (!val) {
            clearFieldError(passwordInput, 'password_error');
            return true;
        }

        if (val.length < 12) {
            setFieldError(passwordInput, 'password_error', 'Password must be at least 12 characters long.');
            return false;
        }

        const missing = [];
        if (!/[A-Z]/.test(val)) missing.push('an uppercase letter');
        if (!/[a-z]/.test(val)) missing.push('a lowercase letter');
        if (!/[0-9]/.test(val)) missing.push('a number');
        if (!/[^A-Za-z0-9]/.test(val)) missing.push('a symbol');

        if (missing.length > 0) {
            setFieldError(passwordInput, 'password_error', 'Include ' + missing.join(', ') + '.');
            return false;
        }

        if (COMMON_PASSWORDS.has(val.toLowerCase())) {
            setFieldError(passwordInput, 'password_error', 'That password is too common. Please choose a stronger one.');
            return false;
        }

        const emailInput = document.getElementById('user_email');
        const emailVal = (emailInput ? emailInput.value : '').trim().toLowerCase();
        const emailLocal = emailVal.split('@')[0];
        if (emailVal && (val.toLowerCase().includes(emailVal) || (emailLocal && emailLocal.length >= 3 && val.toLowerCase().includes(emailLocal)))) {
            setFieldError(passwordInput, 'password_error', 'Password cannot contain your email address.');
            return false;
        }

        clearFieldError(passwordInput, 'password_error');
        return true;
    }

    function validatePasswordConfirmationField(isSubmit = false) {
        const passwordInput = document.getElementById('password');
        const confirmInput = document.getElementById('password_confirmation');
        if (!confirmInput) return true;

        const pwd = passwordInput ? passwordInput.value : '';
        const conf = confirmInput.value || '';

        if (!pwd && !conf) {
            clearFieldError(confirmInput, 'password_confirmation_error');
            return true;
        }

        if (pwd && !conf) {
            if (isSubmit) {
                setFieldError(confirmInput, 'password_confirmation_error', 'Please confirm your new password.');
                return false;
            }
            clearFieldError(confirmInput, 'password_confirmation_error');
            return true;
        }

        if (pwd !== conf) {
            setFieldError(confirmInput, 'password_confirmation_error', 'Passwords do not match.');
            return false;
        }

        clearFieldError(confirmInput, 'password_confirmation_error');
        return true;
    }

    function validateCurrentPasswordField(isSubmit = false) {
        const passwordInput = document.getElementById('password');
        const confirmInput = document.getElementById('password_confirmation');
        const currentInput = document.getElementById('current_password');
        if (!currentInput) return true;

        const changingPassword = Boolean((passwordInput && passwordInput.value.length > 0) || (confirmInput && confirmInput.value.length > 0));
        if (!changingPassword) {
            clearFieldError(currentInput, 'current_password_error');
            return true;
        }

        if (!currentInput.value) {
            if (isSubmit) {
                setFieldError(currentInput, 'current_password_error', 'Enter your current password to set a new one.');
                return false;
            }
            clearFieldError(currentInput, 'current_password_error');
            return true;
        }

        clearFieldError(currentInput, 'current_password_error');
        return true;
    }

    function validateAllFields() {
        const checks = [
            { valid: validateEmailField(), el: document.getElementById('user_email') },
            { valid: validateNewPasswordField(), el: document.getElementById('password') },
            { valid: validatePasswordConfirmationField(true), el: document.getElementById('password_confirmation') },
            { valid: validateCurrentPasswordField(true), el: document.getElementById('current_password') }
        ];

        const firstInvalid = checks.find((c) => !c.valid);
        if (firstInvalid && firstInvalid.el) {
            firstInvalid.el.focus();
            return false;
        }
        return true;
    }

    function updateRemovePhotoButtonVisibility(show) {
        const removeBtn = document.getElementById('remove_profile_image_btn');
        if (!removeBtn) return;
        removeBtn.classList.toggle('d-none', !show);
    }

    function syncSaveBarState() {
        const form = getForm();
        if (!form) return;

        const saveBar = document.getElementById('profile_save_bar');
        const statusEl = document.getElementById('profile_save_status');
        const discardBtn = document.getElementById('discard-profile-btn');
        const submitBtn = document.getElementById('update-profile-btn');

        const dirty = window.isProfileDirty();
        const serverErr = form.dataset.hasServerErrors === 'true';
        const active = dirty || serverErr;

        if (saveBar) {
            saveBar.classList.toggle('is-dirty', active);
        }
        if (submitBtn) {
            submitBtn.disabled = !active;
        }
        if (discardBtn) {
            discardBtn.classList.toggle('d-none', !active);
        }
        if (statusEl) {
            if (hasVisibleErrors()) {
                statusEl.textContent = 'Review highlighted fields';
            } else if (active) {
                statusEl.textContent = 'Unsaved changes';
            } else {
                statusEl.textContent = 'All changes saved';
            }
        }
    }

    function handleImageSelection(input) {
        const errorEl = document.getElementById('avatar_error_msg');
        const previewEl = document.getElementById('image-preview');
        const initialsEl = document.getElementById('initials-preview');
        const removeInput = document.getElementById('remove_profile_image_input');

        handleAvatarSelection(input, {
            title: 'Adjust Profile Photo',
            subtitle: 'Drag to reposition. Scroll, pinch, or use the slider to zoom. The circle shows exactly what will be visible.',
            applyLabel: 'Apply',
            onError: function (message) {
                if (errorEl) {
                    errorEl.textContent = message;
                    errorEl.style.display = 'block';
                }
                syncSaveBarState();
            },
            onApply: function (file, previewUrl) {
                if (errorEl) {
                    errorEl.textContent = '';
                    errorEl.style.display = 'none';
                }
                if (previewEl) {
                    previewEl.setAttribute('src', previewUrl);
                    previewEl.removeAttribute('style');
                }
                if (initialsEl) {
                    initialsEl.setAttribute('style', 'display: none !important;');
                }
                if (removeInput) {
                    removeInput.value = '0';
                }
                updateRemovePhotoButtonVisibility(true);
                window._profileAvatarDirty = true;
                syncSaveBarState();
            }
        });
    }

    function handleRemovePhoto() {
        const fileInput = document.getElementById('profile_image_input');
        const previewEl = document.getElementById('image-preview');
        const initialsEl = document.getElementById('initials-preview');
        const removeInput = document.getElementById('remove_profile_image_input');
        const errorEl = document.getElementById('avatar_error_msg');

        if (fileInput) {
            clearAvatarSelection(fileInput);
        }
        if (previewEl) {
            previewEl.setAttribute('src', '');
            previewEl.setAttribute('style', 'display: none !important;');
        }
        if (initialsEl) {
            initialsEl.removeAttribute('style');
        }
        if (removeInput) {
            removeInput.value = initialProfileState.hasAvatar ? '1' : '0';
        }
        if (errorEl) {
            errorEl.textContent = '';
            errorEl.style.display = 'none';
        }
        window._profileAvatarDirty = false;
        updateRemovePhotoButtonVisibility(false);
        syncSaveBarState();
    }

    function initProfileBaseline() {
        const form = getForm();
        if (!form) {
            window.currentProfileUrl = null;
            return;
        }

        window.currentProfileUrl = window.location.href;
        window.isProfileSubmitting = false;
        window._profileAvatarDirty = false;

        const emailInput = document.getElementById('user_email') || form.querySelector('input[type="email"]');
        const currencySelect = document.getElementById('user_currency_select') || form.querySelector('select[name="user[currency]"]');
        const imagePreview = document.getElementById('image-preview');
        const fileInput = document.getElementById('profile_image_input');
        const removeInput = document.getElementById('remove_profile_image_input');

        if (fileInput) {
            clearAvatarSelection(fileInput);
        }
        if (removeInput) {
            removeInput.value = '0';
        }

        const initialEmail = (
            (emailInput && emailInput.dataset && emailInput.dataset.initialValue)
                ? emailInput.dataset.initialValue
                : (emailInput ? (emailInput.defaultValue || emailInput.getAttribute('value') || emailInput.value || '') : '')
        ).trim();

        if (emailInput) {
            emailInput.dataset.initialValue = initialEmail;
        }

        const defaultOpt = currencySelect ? currencySelect.querySelector('option[selected]') : null;
        const initialCurrency = (
            (currencySelect && currencySelect.dataset && currencySelect.dataset.initialValue)
                ? currencySelect.dataset.initialValue
                : (defaultOpt ? defaultOpt.value : (currencySelect ? currencySelect.value : ''))
        );

        if (currencySelect) {
            currencySelect.dataset.initialValue = initialCurrency;
        }

        let hasAvatar = false;
        let avatarSrc = '';
        if (imagePreview) {
            avatarSrc = imagePreview.getAttribute('src') || '';
            const styleAttr = imagePreview.getAttribute('style') || '';
            const isHidden = imagePreview.style.display === 'none' ||
                styleAttr.includes('display: none') ||
                !avatarSrc;
            hasAvatar = !isHidden;
        }

        initialProfileState = {
            email: initialEmail,
            currency: initialCurrency,
            avatarSrc: avatarSrc,
            hasAvatar: hasAvatar
        };

        updateRemovePhotoButtonVisibility(hasAvatar);

        const passwordInput = document.getElementById('password');
        const passwordConfirmInput = document.getElementById('password_confirmation');
        const currentPasswordInput = document.getElementById('current_password');

        if (passwordInput && !passwordInput.dataset.userModified) passwordInput.value = '';
        if (passwordConfirmInput && !passwordConfirmInput.dataset.userModified) passwordConfirmInput.value = '';
        if (currentPasswordInput && !currentPasswordInput.dataset.userModified) currentPasswordInput.value = '';

        // Submit handler with polite inline validation
        $(form).off('submit.profile_save').on('submit.profile_save', function(e) {
            if (!validateAllFields()) {
                e.preventDefault();
                window.isProfileSubmitting = false;
                syncSaveBarState();
                return false;
            }
            window.isProfileSubmitting = true;
            const submitBtn = document.getElementById('update-profile-btn');
            if (submitBtn) {
                submitBtn.disabled = true;
                submitBtn.textContent = 'Saving...';
            }
        });

        syncSaveBarState();
    }

    window.isProfileDirty = function() {
        const form = getForm();
        if (!form) return false;
        if (window.isProfileSubmitting) return false;

        // 1. Avatar upload or removal check
        const fileInput = document.getElementById('profile_image_input');
        if (fileInput && fileInput.files && fileInput.files.length > 0) {
            return true;
        }
        if (window._profileAvatarDirty) {
            return true;
        }
        const removeInput = document.getElementById('remove_profile_image_input');
        if (removeInput && removeInput.value === '1' && initialProfileState.hasAvatar) {
            return true;
        }

        // 2. Email Address check
        const emailInput = document.getElementById('user_email') || form.querySelector('input[type="email"]');
        if (emailInput) {
            const currentEmail = (emailInput.value || '').trim();
            const initialEmail = (
                (emailInput.dataset && emailInput.dataset.initialValue !== undefined && emailInput.dataset.initialValue !== null)
                    ? emailInput.dataset.initialValue
                    : (emailInput.defaultValue !== undefined && emailInput.defaultValue !== null && emailInput.defaultValue !== ''
                        ? emailInput.defaultValue
                        : (emailInput.getAttribute('value') || initialProfileState.email || currentEmail))
            ).trim();

            if (currentEmail !== initialEmail) {
                return true;
            }
        }

        // 3. Preferred Dashboard Currency check
        const currencySelect = document.getElementById('user_currency_select') || form.querySelector('select[name="user[currency]"]');
        if (currencySelect) {
            const currentCurrency = currencySelect.value;
            const defaultOpt = currencySelect.querySelector('option[selected]');
            const initialCurrency = (
                (currencySelect.dataset && currencySelect.dataset.initialValue !== undefined && currencySelect.dataset.initialValue !== null)
                    ? currencySelect.dataset.initialValue
                    : (defaultOpt ? defaultOpt.value : (initialProfileState.currency || currentCurrency))
            );

            if (currentCurrency !== initialCurrency) {
                return true;
            }
        }

        // 4. Password Settings check
        const passwordInput = document.getElementById('password');
        const passwordConfirmInput = document.getElementById('password_confirmation');
        const currentPasswordInput = document.getElementById('current_password');

        if (passwordInput && passwordInput.value.length > 0) return true;
        if (passwordConfirmInput && passwordConfirmInput.value.length > 0) return true;
        if (currentPasswordInput && currentPasswordInput.value.length > 0) return true;

        return false;
    };

    window.discardProfileChanges = function() {
        const form = getForm();
        if (!form) return;

        form.reset();
        form.dataset.hasServerErrors = 'false';

        // Reset email & currency inputs to baseline
        const emailInput = document.getElementById('user_email') || form.querySelector('input[type="email"]');
        if (emailInput) {
            const baseline = (emailInput.dataset && emailInput.dataset.initialValue) || initialProfileState.email;
            if (baseline) emailInput.value = baseline;
        }

        const currencySelect = document.getElementById('user_currency_select') || form.querySelector('select[name="user[currency]"]');
        if (currencySelect) {
            const baseline = (currencySelect.dataset && currencySelect.dataset.initialValue) || initialProfileState.currency;
            if (baseline) currencySelect.value = baseline;
        }

        // Reset password inputs
        ['password', 'password_confirmation', 'current_password'].forEach((id) => {
            const input = document.getElementById(id);
            if (input) {
                input.value = '';
                delete input.dataset.userModified;
            }
        });

        // Reset file input & photo removal flag
        const fileInput = document.getElementById('profile_image_input');
        if (fileInput) {
            clearAvatarSelection(fileInput);
        }
        const removeInput = document.getElementById('remove_profile_image_input');
        if (removeInput) {
            removeInput.value = '0';
        }

        // Restore initial avatar preview & Remove link visibility
        const previewEl = document.getElementById('image-preview');
        const initialsEl = document.getElementById('initials-preview');
        if (previewEl) {
            if (initialProfileState.hasAvatar) {
                previewEl.setAttribute('src', initialProfileState.avatarSrc);
                previewEl.removeAttribute('style');
                if (initialsEl) initialsEl.setAttribute('style', 'display: none !important;');
            } else {
                previewEl.setAttribute('src', '');
                previewEl.setAttribute('style', 'display: none !important;');
                if (initialsEl) initialsEl.removeAttribute('style');
            }
        }
        updateRemovePhotoButtonVisibility(initialProfileState.hasAvatar);

        // Clear all inline errors & reset dirty flags
        clearAllFieldErrors();
        window._profileAvatarDirty = false;
        window.isProfileSubmitting = false;

        const submitBtn = document.getElementById('update-profile-btn');
        if (submitBtn) {
            submitBtn.textContent = 'Save changes';
        }

        syncSaveBarState();

        if (typeof Turbo !== 'undefined' && Turbo.cache && typeof Turbo.cache.clear === 'function') {
            Turbo.cache.clear();
        }
    };

    function initDelegatedListeners() {
        const doc = $(document);

        // Live dirty tracking across all profile inputs
        doc.off('input.profile_dirty change.profile_dirty', '#edit_profile_form input, #edit_profile_form select')
           .on('input.profile_dirty change.profile_dirty', '#edit_profile_form input, #edit_profile_form select', function () {
               if (this.id === 'password' || this.id === 'password_confirmation' || this.id === 'current_password') {
                   if (this.value.length > 0) {
                       this.dataset.userModified = 'true';
                   } else {
                       delete this.dataset.userModified;
                   }
               }

               // Clear or re-validate inline errors while editing
               if (this.id === 'user_email' && this.classList.contains('is-invalid')) {
                   validateEmailField();
               } else if (this.id === 'password') {
                   if (this.classList.contains('is-invalid')) validateNewPasswordField();
                   const conf = document.getElementById('password_confirmation');
                   if (conf && conf.value.length > 0) validatePasswordConfirmationField(false);
                   validateCurrentPasswordField(false);
               } else if (this.id === 'password_confirmation') {
                   validatePasswordConfirmationField(false);
                   validateCurrentPasswordField(false);
               } else if (this.id === 'current_password' && this.classList.contains('is-invalid')) {
                   validateCurrentPasswordField(false);
               }

               syncSaveBarState();
           });

        // Polite inline validation on blur
        doc.off('blur.profile_val', '#user_email').on('blur.profile_val', '#user_email', function() {
            validateEmailField();
            syncSaveBarState();
        });

        doc.off('blur.profile_val', '#password').on('blur.profile_val', '#password', function() {
            validateNewPasswordField();
            syncSaveBarState();
        });

        doc.off('blur.profile_val', '#password_confirmation').on('blur.profile_val', '#password_confirmation', function() {
            validatePasswordConfirmationField(false);
            syncSaveBarState();
        });

        doc.off('blur.profile_val', '#current_password').on('blur.profile_val', '#current_password', function() {
            validateCurrentPasswordField(false);
            syncSaveBarState();
        });

        // Discard button in sticky save bar
        doc.off('click.profile_discard', '#discard-profile-btn').on('click.profile_discard', '#discard-profile-btn', function () {
            window.discardProfileChanges();
        });

        // Remove photo text button
        doc.off('click.profile_remove_photo', '#remove_profile_image_btn').on('click.profile_remove_photo', '#remove_profile_image_btn', function () {
            handleRemovePhoto();
        });

        // Click or keyboard activate avatar preview to open file picker
        doc.off('click.profile', '#image-preview-wrapper').on('click.profile', '#image-preview-wrapper', function (e) {
            const $fileInput = $('#profile_image_input');
            if ($(e.target).is($fileInput) || $(e.target).closest('label').length > 0) {
                return;
            }
            $fileInput.click();
        });

        doc.off('keydown.profile', '#image-preview-wrapper').on('keydown.profile', '#image-preview-wrapper', function (e) {
            if (e.key === 'Enter' || e.key === ' ') {
                e.preventDefault();
                $('#profile_image_input').click();
            }
        });

        doc.off('keydown.profile_pw_toggle', '.pe-password-toggle').on('keydown.profile_pw_toggle', '.pe-password-toggle', function (e) {
            if (e.key === 'Enter' || e.key === ' ') {
                e.preventDefault();
                $(this).trigger('click');
            }
        });

        doc.off('click.profile', '#profile_image_input').on('click.profile', '#profile_image_input', function (e) {
            e.stopPropagation();
        });

        // Handle image selection -> crop/position modal before preview
        doc.off('change.profile', '#profile_image_input').on('change.profile', '#profile_image_input', function () {
            handleImageSelection(this);
        });

        // In-modal AJAX submission for Delete Account verification so wrong password / rate limit
        // errors display inline without closing the modal or losing scroll position.
        let isDeleteAccountSubmitting = false;

        function clearDeleteAccountModalErrors() {
            clearFieldError(
                document.getElementById('delete_account_current_password'),
                'delete_account_current_password_error'
            );
            const formErr = document.getElementById('delete_account_form_error');
            if (formErr) {
                formErr.textContent = '';
                formErr.style.display = 'none';
            }
        }

        function showDeleteAccountFormError(message) {
            const formErr = document.getElementById('delete_account_form_error');
            if (formErr) {
                formErr.textContent = message;
                formErr.style.display = 'block';
            }
        }

        function resetDeleteAccountModalState() {
            clearDeleteAccountModalErrors();
            const passwordInput = document.getElementById('delete_account_current_password');
            if (passwordInput) {
                passwordInput.value = '';
                passwordInput.type = 'password';
            }
            const toggleIcon = document.querySelector('#delete_account_password_group .toggle-password-icon');
            if (toggleIcon) {
                toggleIcon.classList.remove('fa-eye-slash');
                toggleIcon.classList.add('fa-eye');
            }
            const submitBtn = document.getElementById('send_account_deletion_email_btn');
            if (submitBtn) {
                submitBtn.disabled = false;
                submitBtn.removeAttribute('aria-busy');
                submitBtn.textContent = 'Send verification email';
            }
            isDeleteAccountSubmitting = false;
        }

        doc.off('input.profile_delete_pw', '#delete_account_current_password')
           .on('input.profile_delete_pw', '#delete_account_current_password', function () {
               clearDeleteAccountModalErrors();
           });

        doc.off('shown.bs.modal.profile_delete', '#deleteAccountModal')
           .on('shown.bs.modal.profile_delete', '#deleteAccountModal', function () {
               clearDeleteAccountModalErrors();
               const passwordInput = document.getElementById('delete_account_current_password');
               if (passwordInput) passwordInput.focus();
           });

        doc.off('hidden.bs.modal.profile_delete', '#deleteAccountModal')
           .on('hidden.bs.modal.profile_delete', '#deleteAccountModal', function () {
               resetDeleteAccountModalState();
           });

        doc.off('submit.profile_delete', '#request_account_deletion_form')
           .on('submit.profile_delete', '#request_account_deletion_form', async function (e) {
               e.preventDefault();
               if (isDeleteAccountSubmitting) return;

               const form = this;
               const passwordInput = document.getElementById('delete_account_current_password');
               const submitBtn = document.getElementById('send_account_deletion_email_btn');

               clearDeleteAccountModalErrors();

               if (!passwordInput || !passwordInput.value) {
                   setFieldError(
                       passwordInput,
                       'delete_account_current_password_error',
                       'Please enter your current password.'
                   );
                   if (passwordInput) passwordInput.focus();
                   return;
               }

               const csrfMeta = document.querySelector('meta[name="csrf-token"]');
               const authInput = form.querySelector('input[name="authenticity_token"]');
               const csrfToken = (csrfMeta && csrfMeta.getAttribute('content')) || (authInput && authInput.value) || '';

               isDeleteAccountSubmitting = true;
               let didSucceed = false;
               if (submitBtn) {
                   submitBtn.disabled = true;
                   submitBtn.setAttribute('aria-busy', 'true');
                   submitBtn.textContent = 'Sending...';
               }

               try {
                   const response = await fetch(form.action, {
                       method: 'POST',
                       credentials: 'same-origin',
                       headers: {
                           'Accept': 'application/json',
                           'X-CSRF-Token': csrfToken,
                           'X-Requested-With': 'XMLHttpRequest'
                       },
                       body: new FormData(form)
                   });

                   let payload = null;
                   const contentType = response.headers.get('content-type') || '';
                   if (contentType.includes('application/json')) {
                       payload = await response.json();
                   }

                   if (response.ok && payload && payload.ok) {
                       didSucceed = true;
                       const rawRedirect = typeof payload.redirect_url === 'string' ? payload.redirect_url.trim() : '';
                       const safeRedirect = (rawRedirect.startsWith('/') && !rawRedirect.startsWith('//'))
                           ? rawRedirect
                           : window.location.pathname;
                       window.location.assign(safeRedirect);
                       return;
                   }

                   let errorMsg = (payload && payload.error) || 'Could not verify your password. Please try again.';
                   if (response.status === 401 || response.status === 403 || (response.status === 422 && !payload)) {
                       errorMsg = 'Your session expired. Please refresh the page and try again.';
                   }

                   if (payload && payload.field === 'current_password') {
                       setFieldError(passwordInput, 'delete_account_current_password_error', errorMsg);
                       passwordInput.focus();
                       passwordInput.select();
                   } else {
                       showDeleteAccountFormError(errorMsg);
                   }
               } catch (_err) {
                   showDeleteAccountFormError('Network error while sending verification email. Please check your connection and try again.');
               } finally {
                   if (!didSucceed) {
                       isDeleteAccountSubmitting = false;
                       if (submitBtn) {
                           submitBtn.disabled = false;
                           submitBtn.removeAttribute('aria-busy');
                           submitBtn.textContent = 'Send verification email';
                       }
                   }
               }
           });
    }

    initDelegatedListeners();

    function runOnEveryLoad() {
        initProfileBaseline();
        hideSkeleton('profile_skeleton', 'profile_content');
    }

    window.initEditProfile = runOnEveryLoad;

    $(document).on('turbo:load', runOnEveryLoad);
    $(document).on('turbo:render', runOnEveryLoad);
    $(document).on('DOMContentLoaded', runOnEveryLoad);

    document.addEventListener('turbo:load', runOnEveryLoad);
    document.addEventListener('turbo:render', runOnEveryLoad);
    document.addEventListener('DOMContentLoaded', runOnEveryLoad);
})();
