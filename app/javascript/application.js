// Lazy load page-specific modules to reduce initial bundle size
// Each module is dynamically imported only when needed based on the current path
function loadPageSpecificModules() {
  const path = window.location.pathname;

  // Use dynamic imports with webpack/esbuild magic comments for chunk naming
  if (path.includes('/invoices')) {
    if (path.match(/\/invoices\/?$/)) {
      import(/* webpackChunkName: "index_invoice" */ './index_invoice');
    } else if (path.match(/\/invoices\/new/) || path.match(/\/invoices\/\d+\/edit/)) {
      import(/* webpackChunkName: "invoice" */ './invoice');
    } else if (path.match(/\/invoices\/\d+$/)) {
      import(/* webpackChunkName: "view_invoice" */ './view_invoice');
    }
  }

  if (path === '/' || path.includes('/dashboard')) {
    import(/* webpackChunkName: "dashboard" */ './dashboard').then(module => {
      if (module && typeof module.initAnalyticsDashboard === 'function') {
        module.initAnalyticsDashboard();
      }
    }).catch(err => console.error('[Dashboard] Failed to load module:', err));
  }

  if (path.includes('/tax_submissions')) {
    if (path.includes('/tax_submissions/home')) {
      import(/* webpackChunkName: "client_submissions" */ './client_submissions');
    } else {
      import(/* webpackChunkName: "admin_client_submissions" */ './admin_client_submissions');
    }
  }

  if (path.includes('/admin')) {
    import(/* webpackChunkName: "admin_client_submissions" */ './admin_client_submissions');
  }

  if (path.includes('/locations')) {
    import(/* webpackChunkName: "locations" */ './locations');
  }

  if (path.includes('/subscriptions') || path.includes('/price_adjustments')) {
    import(/* webpackChunkName: "subscriptions" */ './subscriptions');
  }

  if (path.includes('/companies')) {
    import(/* webpackChunkName: "companies" */ './companies');
  }


  if (path.includes('/profile/edit') || path.includes('/edit_profile') || path.includes('/users/edit')) {
    import(/* webpackChunkName: "edit_profile" */ './edit_profile');
  }
}

// Always load skeleton loader utility
import './skeleton_loader';

// Always load network search (small utility)
import './network_search';

// Global action button spamming and double-submit prevention
import './action_spam_prevention';

// Close other open dropdowns when a DataTable row dropdown is opened (prevents overlap)
import './datatable_dropdown_fix';

// Activity timeline for audit history
import { initActivityTimeline } from './activity_timeline';

// Edit profile unsaved changes and interactions
import './edit_profile';

// Ensure any legacy service workers are unregistered on load.
if ('serviceWorker' in navigator) {
  window.addEventListener('load', async () => {
    const registrations = await navigator.serviceWorker.getRegistrations();
    for (const registration of registrations) {
      console.log('[PWA] Unregistering service worker:', registration.scope);
      await registration.unregister();
    }
  });
}

import Rails from "@rails/ujs";
import "@hotwired/turbo-rails";
import { Turbo } from "@hotwired/turbo-rails";

window.isInvoiceFormDirty = false;
window.isNavigatingConfirmed = false;
window.isUnsavedModalActive = false;
window.pendingNavigation = null;

// Unified dirty state checker across all supported forms (Invoice, Edit Profile, etc.)
window.hasUnsavedChanges = function () {
  if (window.isInvoiceFormDirty) return true;
  if (typeof window.isProfileDirty === 'function') {
    return window.isProfileDirty();
  }
  return false;
};

// Discards unsaved modifications across forms and purges Turbo cached snapshots
window.discardAllUnsavedChanges = function () {
  window.isInvoiceFormDirty = false;
  if (typeof window.discardProfileChanges === 'function') {
    window.discardProfileChanges();
  }
  if (typeof Turbo !== 'undefined' && Turbo.cache && typeof Turbo.cache.clear === 'function') {
    Turbo.cache.clear();
  }
};

window.showUnsavedChangesModal = function ({
  title = "Unsaved Changes",
  message = "You have unsaved changes. Are you sure you want to discard them?",
  confirmText = "Yes, Discard",
  cancelText = "Cancel"
} = {}) {
  return new Promise((resolve) => {
    // Remove any leftover modal elements or backdrops
    const existingModal = document.getElementById('turboConfirmModal');
    if (existingModal) {
      existingModal.remove();
    }
    document.querySelectorAll('.modal-backdrop').forEach(el => el.remove());
    document.body.classList.remove('modal-open');
    document.body.style.removeProperty('overflow');
    document.body.style.removeProperty('padding-right');

    const modalHtml = `
      <div class="modal fade" id="turboConfirmModal" tabindex="-1" aria-hidden="true">
        <div class="modal-dialog modal-dialog-centered">
          <div class="modal-content">
            <div class="modal-header">
              <h5 class="modal-title">${title}</h5>
              <button type="button" class="btn-close" data-bs-dismiss="modal" aria-label="Close"></button>
            </div>
            <div class="modal-body">
              <p class="mb-0">${message}</p>
            </div>
            <div class="modal-footer">
              <button type="button" class="btn btn-back px-3" data-bs-dismiss="modal" id="turboConfirmCancel">${cancelText}</button>
              <button type="button" class="btn btn-danger px-3" id="turboConfirmAccept">${confirmText}</button>
            </div>
          </div>
        </div>
      </div>
    `;

    document.body.insertAdjacentHTML('beforeend', modalHtml);

    const modalElement = document.getElementById('turboConfirmModal');
    let resolved = false;

    function cleanupModal() {
      if (modalElement && modalElement.parentNode) {
        modalElement.remove();
      }
      document.querySelectorAll('.modal-backdrop').forEach(el => el.remove());
      document.body.classList.remove('modal-open');
      document.body.style.removeProperty('overflow');
      document.body.style.removeProperty('padding-right');
    }

    // Fallback if bootstrap is undefined or missing
    if (typeof bootstrap === 'undefined' || !bootstrap.Modal) {
      console.warn("Bootstrap not found, falling back to native confirm");
      const userConfirmed = window.confirm(message);
      if (userConfirmed) {
        window.discardAllUnsavedChanges();
        window.isNavigatingConfirmed = true;
      }
      cleanupModal();
      resolve(userConfirmed);
      return;
    }

    let modal;
    try {
      modal = new bootstrap.Modal(modalElement);
    } catch (e) {
      console.error(e);
      const userConfirmed = window.confirm(message);
      if (userConfirmed) {
        window.discardAllUnsavedChanges();
        window.isNavigatingConfirmed = true;
      }
      cleanupModal();
      resolve(userConfirmed);
      return;
    }

    const acceptBtn = document.getElementById('turboConfirmAccept');
    if (acceptBtn) {
      acceptBtn.addEventListener('click', () => {
        if (!resolved) {
          resolved = true;
          window.discardAllUnsavedChanges();
          window.isNavigatingConfirmed = true;
          try { modal.hide(); } catch (e) {}
          cleanupModal();
          resolve(true);
        }
      });
    }

    const cancelBtn = document.getElementById('turboConfirmCancel');
    if (cancelBtn) {
      cancelBtn.addEventListener('click', () => {
        if (!resolved) {
          resolved = true;
          window.isNavigatingConfirmed = false;
          try { modal.hide(); } catch (e) {}
          cleanupModal();
          resolve(false);
        }
      });
    }

    modalElement.addEventListener('hidden.bs.modal', () => {
      cleanupModal();
      if (!resolved) {
        resolved = true;
        window.isNavigatingConfirmed = false;
        resolve(false);
      }
    });

    modal.show();
  });
};

const handleCustomConfirm = (message, element) => {
  let finalMessage = message;
  let title = "Confirmation";
  let confirmText = "OK";
  let cancelText = "Cancel";

  let isLogout = false;
  let isDiscard = false;

  try {
    if (element) {
      isLogout = element.id === 'logout-btn' ||
        element.id === 'mobile-logout-btn' ||
        element.id === 'header_logout_btn' ||
        (typeof element.closest === 'function' && element.closest('#logout-btn, #mobile-logout-btn, #header_logout_btn') !== null) ||
        message.toLowerCase().includes('log out');

      isDiscard = element.classList?.contains('discard-btn') ||
        element.classList?.contains('discard-form') ||
        (typeof element.closest === 'function' && (element.closest('.discard-btn') !== null || element.closest('.discard-form') !== null)) ||
        message.toLowerCase().includes('discard');
    } else {
      isLogout = message.toLowerCase().includes('log out');
      isDiscard = message.toLowerCase().includes('discard');
    }
  } catch (e) {
    console.error(e);
  }

  if (window.hasUnsavedChanges() && (isLogout || isDiscard)) {
    title = "Unsaved Changes";
    finalMessage = "You have unsaved changes. Are you sure you want to discard them?";
    confirmText = isLogout ? "Continue" : "Yes, Discard";
  }

  return window.showUnsavedChangesModal({ title, message: finalMessage, confirmText, cancelText });
};

if (typeof Turbo !== "undefined" && Turbo.setConfirmMethod) {
  Turbo.setConfirmMethod(handleCustomConfirm);
}
if (typeof Turbo !== "undefined" && Turbo.config && Turbo.config.forms) {
  Turbo.config.forms.confirm = handleCustomConfirm;
}

// Intercept Turbo navigation when form contains unsaved changes
document.addEventListener("turbo:before-visit", (event) => {
  if (window.hasUnsavedChanges() && !window.isNavigatingConfirmed) {
    event.preventDefault();
    const targetUrl = event.detail.url;
    const action = event.detail.action || "advance";
    const currentUrl = window.currentProfileUrl || window.location.href;

    // If confirmation modal is already actively displayed, update intended destination and avoid duplicate pop-up
    if (window.isUnsavedModalActive) {
      window.pendingNavigation = { url: targetUrl, action, currentUrl };
      return;
    }

    window.pendingNavigation = { url: targetUrl, action, currentUrl };
    window.isUnsavedModalActive = true;

    window.showUnsavedChangesModal({
      title: "Unsaved Changes",
      message: "You have unsaved changes. Are you sure you want to discard them?",
      confirmText: "Yes, Discard",
      cancelText: "Cancel"
    }).then((confirmed) => {
      window.isUnsavedModalActive = false;
      const intended = window.pendingNavigation || { url: targetUrl, action, currentUrl };
      window.pendingNavigation = null;

      if (confirmed) {
        window.discardAllUnsavedChanges();
        window.isNavigatingConfirmed = true;
        if (typeof Turbo !== "undefined" && Turbo.visit) {
          Turbo.visit(intended.url, { action: intended.action });
        } else {
          window.location.href = (typeof intended.url === "string") ? intended.url : intended.url.href;
        }
      } else {
        window.isNavigatingConfirmed = false;
        if (window.location.href !== intended.currentUrl) {
          window.history.pushState(null, '', intended.currentUrl);
        }
      }
    });
  }
});

// Intercept non-Turbo internal link clicks when form is dirty
document.addEventListener("click", (event) => {
  if (!window.hasUnsavedChanges() || window.isNavigatingConfirmed) return;

  const link = event.target.closest("a[href]");
  if (!link) return;

  if (link.dataset.turboConfirm || link.getAttribute("data-turbo-confirm")) return;

  const href = link.getAttribute("href");
  if (!href || href === "#" || href.startsWith("javascript:") || href.startsWith("#")) return;
  if (link.dataset.bsToggle || link.dataset.bsDismiss) return;
  if (link.target === "_blank") return;

  // If modal is already displayed, preserve newest intended destination and avoid duplicate pop-up
  if (window.isUnsavedModalActive) {
    event.preventDefault();
    event.stopPropagation();
    window.pendingNavigation = { url: link.href, action: "advance", currentUrl: window.currentProfileUrl || window.location.href };
    return;
  }

  if (link.dataset.turbo === "false" || link.getAttribute("data-turbo") === "false") {
    event.preventDefault();
    const currentUrl = window.currentProfileUrl || window.location.href;
    window.pendingNavigation = { url: link.href, action: "advance", currentUrl };
    window.isUnsavedModalActive = true;

    window.showUnsavedChangesModal({
      title: "Unsaved Changes",
      message: "You have unsaved changes. Are you sure you want to discard them?",
      confirmText: "Yes, Discard",
      cancelText: "Cancel"
    }).then((confirmed) => {
      window.isUnsavedModalActive = false;
      const intended = window.pendingNavigation || { url: link.href, currentUrl };
      window.pendingNavigation = null;

      if (confirmed) {
        window.discardAllUnsavedChanges();
        window.isNavigatingConfirmed = true;
        window.location.href = (typeof intended.url === "string") ? intended.url : intended.url.href;
      } else {
        window.isNavigatingConfirmed = false;
      }
    });
  }
}, true);

// Browser Back/Forward navigation listener for where supported
window.addEventListener("popstate", () => {
  if (window.hasUnsavedChanges && window.hasUnsavedChanges() && !window.isNavigatingConfirmed) {
    if (window.isUnsavedModalActive) return;

    const currentUrl = window.currentProfileUrl || window.location.href;
    const targetUrl = window.location.href;
    window.isUnsavedModalActive = true;
    window.pendingNavigation = { url: targetUrl, action: "restore", currentUrl };

    window.showUnsavedChangesModal({
      title: "Unsaved Changes",
      message: "You have unsaved changes. Are you sure you want to discard them?",
      confirmText: "Yes, Discard",
      cancelText: "Cancel"
    }).then((confirmed) => {
      window.isUnsavedModalActive = false;
      const intended = window.pendingNavigation || { url: targetUrl, action: "restore", currentUrl };
      window.pendingNavigation = null;

      if (confirmed) {
        window.discardAllUnsavedChanges();
        window.isNavigatingConfirmed = true;
        if (typeof Turbo !== "undefined" && Turbo.visit) {
          Turbo.visit(intended.url, { action: intended.action || "restore" });
        } else {
          window.location.href = (typeof intended.url === "string") ? intended.url : intended.url.href;
        }
      } else {
        window.isNavigatingConfirmed = false;
        if (window.location.href !== intended.currentUrl) {
          window.history.pushState(null, '', intended.currentUrl);
        }
      }
    });
  }
});

// Browser tab reload / close / external navigation alert
window.addEventListener("beforeunload", (event) => {
  if (window.hasUnsavedChanges() && !window.isNavigatingConfirmed) {
    event.preventDefault();
    event.returnValue = "";
    return "";
  }
});

import { Application } from "@hotwired/stimulus";
Rails.start();

// Initialize Stimulus application
const stimulusApplication = Application.start();

// Configure Stimulus
stimulusApplication.debug = false;

// Import Stimulus controllers explicitly (import.meta.glob not supported by esbuild)
import EmailValidationController from './controllers/email_validation_controller';
import LazyLoaderController from './controllers/lazy_loader_controller';
import PasswordToggleController from './controllers/password_toggle_controller';
import SidebarController from './controllers/sidebar_controller';
import PasswordValidationController from './controllers/password_validation_controller';
import NotificationsController from './controllers/notifications_controller';

// Register all controllers
stimulusApplication.register('email-validation', EmailValidationController);
stimulusApplication.register('lazy-loader', LazyLoaderController);
stimulusApplication.register('password-toggle', PasswordToggleController);
stimulusApplication.register('sidebar', SidebarController);
stimulusApplication.register('password-validation', PasswordValidationController);
stimulusApplication.register('notifications', NotificationsController);

// Observer for live toast notifications inserted via Turbo Streams
function observeLiveToasts() {
  const container = document.getElementById('live_notification_toasts');
  if (!container) return;

  const observer = new MutationObserver((mutations) => {
    mutations.forEach((mutation) => {
      mutation.addedNodes.forEach((node) => {
        if (node.nodeType === 1 && node.classList.contains('live-notification-toast')) {
          if (typeof bootstrap !== 'undefined' && bootstrap.Toast) {
            const bsToast = new bootstrap.Toast(node, { delay: 7000, autohide: true });
            bsToast.show();
          }
        }
      });
    });
  });

  observer.observe(container, { childList: true });
}

document.addEventListener('DOMContentLoaded', observeLiveToasts);
document.addEventListener('turbo:load', observeLiveToasts);

function updateThemeUI(theme) {
  const btns = [
    document.getElementById('theme_toggle_btn'),
    document.getElementById('header_theme_toggle_btn')
  ];

  btns.forEach(btn => {
    if (!btn) return;
    const icon = btn.querySelector('i');
    const text = btn.querySelector('.app-text');

    if (theme === 'dark') {
      if (icon) {
        icon.classList.remove('fa-moon');
        icon.classList.add('fa-sun');
      }
      if (text) text.textContent = 'Light Mode';
    } else {
      if (icon) {
        icon.classList.remove('fa-sun');
        icon.classList.add('fa-moon');
      }
      if (text) text.textContent = 'Dark Mode';
    }
  });

  const headerThemeStatus = document.getElementById('header_theme_status');
  if (headerThemeStatus) {
    headerThemeStatus.textContent = theme.charAt(0).toUpperCase() + theme.slice(1) + ' Mode';
  }
}

function handleThemeToggle(e) {
  if (e && e.preventDefault) e.preventDefault();
  const currentTheme = document.documentElement.getAttribute('data-theme') || 'light';
  const newTheme = currentTheme === 'light' ? 'dark' : 'light';

  console.log('Theme toggle clicked. Current:', currentTheme, 'New:', newTheme);

  // Synchronously persist theme immediately to localStorage & cookies to prevent flash during navigation
  try {
    localStorage.setItem('user_theme', newTheme);
  } catch (err) {
    console.error('Failed to set theme in localStorage:', err);
  }
  document.cookie = `user_theme=${newTheme}; path=/; max-age=31536000; SameSite=Lax`;

  // Disable transitions temporarily to prevent awkward color shifting
  const css = document.createElement('style');
  css.appendChild(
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
  document.head.appendChild(css);

  document.documentElement.setAttribute('data-theme', newTheme);
  document.documentElement.setAttribute('data-bs-theme', newTheme);
  if (document.body) {
    document.body.setAttribute('data-theme', newTheme);
  }

  const metaThemeTag = document.querySelector('meta[name="user-theme"]');
  if (metaThemeTag) {
    metaThemeTag.setAttribute('content', newTheme);
  }

  // Invalidate Turbo cache immediately so stale snapshots from the previous theme are never restored
  if (typeof Turbo !== 'undefined' && Turbo.cache && typeof Turbo.cache.clear === 'function') {
    Turbo.cache.clear();
  }

  const csrfToken = document.querySelector('meta[name="csrf-token"]')?.getAttribute('content');
  if (csrfToken) {
    fetch('/profile/theme', {
      method: 'PATCH',
      headers: {
        'Content-Type': 'application/json',
        'X-CSRF-Token': csrfToken
      },
      body: JSON.stringify({ theme: newTheme })
    }).catch(err => console.error('Failed to save theme:', err));
  }

  updateThemeUI(newTheme);

  // Update dynamic elements that don't automatically respond to theme changes
  updateDynamicElementsForTheme(newTheme, document);

  // Dispatch custom events to notify components of theme change
  const event = new CustomEvent('theme:changed', { detail: { theme: newTheme } });
  document.dispatchEvent(event);
  const windowEvent = new CustomEvent('themeChanged', { detail: { theme: newTheme } });
  window.dispatchEvent(windowEvent);

  // Force repaint before re-enabling transitions
  const _ = window.getComputedStyle(css).opacity;
  document.head.removeChild(css);
}

function updateDynamicElementsForTheme(theme, root = document) {
  // Update all badges that use theme-dependent classes (both subtle and solid)
  const allBadges = root.querySelectorAll('.badge.bg-primary-subtle, .badge.bg-primary, .badge.bg-success-subtle, .badge.bg-success, .badge.bg-danger-subtle, .badge.bg-danger, .badge.bg-info-subtle, .badge.bg-info');
  allBadges.forEach(badge => {
    if (theme === 'dark') {
      // Convert to solid colors in dark mode
      if (badge.classList.contains('bg-primary-subtle')) {
        badge.classList.remove('bg-primary-subtle', 'text-primary');
        badge.classList.add('bg-primary', 'text-white');
      }
      if (badge.classList.contains('bg-success-subtle')) {
        badge.classList.remove('bg-success-subtle', 'text-success-emphasis', 'text-success');
        badge.classList.add('bg-success', 'text-white');
      }
      if (badge.classList.contains('bg-danger-subtle')) {
        badge.classList.remove('bg-danger-subtle', 'text-danger');
        badge.classList.add('bg-danger', 'text-white');
      }
      if (badge.classList.contains('bg-info-subtle')) {
        badge.classList.remove('bg-info-subtle', 'text-info');
        badge.classList.add('bg-info', 'text-white');
      }
    } else {
      // Convert back to subtle colors in light mode
      if (badge.classList.contains('bg-primary')) {
        badge.classList.remove('bg-primary', 'text-white');
        badge.classList.add('bg-primary-subtle', 'text-primary');
      }
      if (badge.classList.contains('bg-success')) {
        badge.classList.remove('bg-success', 'text-white');
        badge.classList.add('bg-success-subtle', 'text-success-emphasis');
      }
      if (badge.classList.contains('bg-danger')) {
        badge.classList.remove('bg-danger', 'text-white');
        badge.classList.add('bg-danger-subtle', 'text-danger');
      }
      if (badge.classList.contains('bg-info')) {
        badge.classList.remove('bg-info', 'text-white');
        badge.classList.add('bg-info-subtle', 'text-info');
      }
    }
  });

  // Update DataTables if they exist
  if (typeof $ !== 'undefined' && $.fn.DataTable) {
    const $root = $(root);
    const $tables = $root.find('.dataTable').add($root.filter('.dataTable'));
    $tables.each(function () {
      if ($.fn.DataTable.isDataTable(this)) {
        const dt = $(this).DataTable();
        // Redraw without resetting paging to apply new theme styles
        dt.draw(false);
      }
    });

    // Update DataTable pagination and info elements
    $root.find('.dataTables_wrapper .dataTables_info, .dataTables_wrapper .dataTables_paginate').each(function () {
      this.style.color = 'var(--text-main)';
    });
  }

  // Force form controls to recalculate their styles
  const formControls = root.querySelectorAll('.form-control, .form-select');
  formControls.forEach(control => {
    // Temporarily remove and re-add the class to force style recalculation
    const className = control.className;
    control.className = '';
    control.className = className;
  });

  // Specifically handle file inputs in modals
  const modalFileInputs = root.querySelectorAll('.modal .file-upload-input, .modal input[type="file"]');
  modalFileInputs.forEach(input => {
    // Force style recalculation for file inputs
    const className = input.className;
    input.className = '';
    input.className = className;

    // Also update the file selector button style if it exists
    if (input.style) {
      input.style.backgroundColor = '';
      input.style.color = '';
      input.style.borderColor = '';
    }
  });
}

// Event delegation handler for theme toggle clicks
function handleThemeToggleEvent(e) {
  const themeBtn = e.target.closest('#theme_toggle_btn, #header_theme_toggle_btn');
  if (themeBtn) {
    handleThemeToggle(e);
  }
}

/**
 * Maps a given pathname/URL string to its corresponding sidebar navigation key.
 */
export function getActiveNavItemKey(pathname) {
  if (!pathname) return null;
  let path = pathname;
  try {
    if (path.startsWith('http://') || path.startsWith('https://')) {
      path = new URL(path).pathname;
    } else {
      path = path.split('?')[0].split('#')[0];
    }
  } catch (e) {}
  path = path.replace(/\/+$/, '') || '/';

  if (path === '/' || path === '/dashboard' || path.startsWith('/dashboard/')) {
    return 'dashboard';
  }
  if (path.startsWith('/tax_submissions') || path.startsWith('/admin')) {
    return 'taxes';
  }
  if (path.startsWith('/invoices')) {
    return 'invoices';
  }
  if (path.startsWith('/subscriptions') || path.startsWith('/price_adjustments')) {
    return 'subscriptions';
  }
  if (path.startsWith('/locations')) {
    return 'locations';
  }
  if (path.startsWith('/networks')) {
    return 'networks';
  }
  if (path.startsWith('/messages')) {
    return 'messages';
  }
  if (path.startsWith('/notifications')) {
    return 'notifications';
  }
  if (path.startsWith('/profile/edit') || path.startsWith('/users/edit')) {
    return 'user-profile';
  }
  if (path.startsWith('/companies')) {
    return 'company-profile';
  }
  return null;
}

/**
 * Synchronizes the active page navigation item in the sidebar across fast page switches,
 * Turbo transitions, cache previews, and history traversal.
 */
export function syncSidebarActiveNav(root = document, targetPath = window.location.pathname) {
  if (!root) return;
  const activeKey = getActiveNavItemKey(targetPath);
  const navItems = root.querySelectorAll ? root.querySelectorAll('.app-menu-list li[data-nav-item]') : [];
  if (!navItems || navItems.length === 0) return;

  navItems.forEach((li) => {
    const key = li.getAttribute('data-nav-item');
    if (activeKey && key === activeKey) {
      li.classList.add('app-active');
    } else {
      li.classList.remove('app-active');
    }
  });
}

function initApplication() {
  // Theme Toggle Logic - Synchronize from meta tag or document attribute
  const metaTheme = document.querySelector('meta[name="user-theme"]')?.getAttribute('content');
  const docTheme = document.documentElement.getAttribute('data-theme');
  const savedTheme = metaTheme || docTheme || 'light';

  document.documentElement.setAttribute('data-theme', savedTheme);
  document.documentElement.setAttribute('data-bs-theme', savedTheme);
  if (document.body) {
    document.body.setAttribute('data-theme', savedTheme);
  }

  const metaEl = document.querySelector('meta[name="user-theme"]');
  if (metaEl && metaEl.getAttribute('content') !== savedTheme) {
    metaEl.setAttribute('content', savedTheme);
  }

  const isAuthenticated = document.body?.getAttribute('data-authenticated') === 'true';
  if (isAuthenticated) {
    try { localStorage.setItem('user_theme', savedTheme); } catch (e) {}
    if (!document.cookie.includes(`user_theme=${savedTheme}`)) {
      document.cookie = `user_theme=${savedTheme}; path=/; max-age=31536000; SameSite=Lax`;
    }
  } else {
    try { localStorage.removeItem('user_theme'); } catch (e) {}
    document.cookie = "user_theme=; path=/; max-age=0; SameSite=Lax";
  }

  // Initial UI update
  updateThemeUI(savedTheme);

  // Initialize dynamic elements for current theme
  updateDynamicElementsForTheme(savedTheme, document);

  // Setup theme toggle button listener using vanilla JS event delegation
  document.removeEventListener('click', handleThemeToggleEvent);
  document.addEventListener('click', handleThemeToggleEvent);

  // Initialize activity timeline listeners
  initActivityTimeline();

  // password toggle handler - delegated event
  $(document).off('click.pw-toggle').on('click.pw-toggle', '.toggle-password-icon, .input-group-text', function (event) {
    const $wrapper = $(this);
    const $icon = $wrapper.is('.toggle-password-icon') ? $wrapper : $wrapper.find('.toggle-password-icon');
    if (!$icon.length) return;

    // If the click originated from an icon inside an input-group-text, ignore the icon event and let the input-group-text handle it to prevent double-firing
    if ($wrapper.is('.toggle-password-icon') && $wrapper.closest('.input-group-text').length) {
      return;
    }

    event.preventDefault();

    const $inputGroup = $wrapper.closest('.input-group');
    const $input = $inputGroup.find('input[type="password"], input[type="text"].toggle-password-input, input[name*="password"]').first();

    if ($input.length) {
      if ($input.attr('type') === 'password') {
        $input.attr('type', 'text');
        $icon.removeClass('fa-eye').addClass('fa-eye-slash');
      } else {
        $input.attr('type', 'password');
        $icon.removeClass('fa-eye-slash').addClass('fa-eye');
      }
    }
  });

  // Sidenav toggle function 
  const $menuToggle = $("#desktop_menu_toggle");
  const $mobileToggle = $("#mobile_menu_toggle");
  const $mobileClose = $("#mobile_menu_close");
  const $sidebar = $(".app-sidebar");
  const $body = $("body");
  // Exclude the theme toggle button from the menu list items
  const $menuListItems = $(".app-menu-list li").not("#theme_toggle_btn");

  // Remove existing handlers to prevent duplicate binding
  $menuToggle.off("click");
  $mobileToggle.off("click");
  $mobileClose.off("click");
  $menuListItems.off("click");
  $(document).off("keyup.sidebar");
  $(window).off("resize.sidebar_state");

  // Restore desktop sidebar state
  const isDesktop = window.innerWidth > 991.98;
  const isDesktopExpanded = localStorage.getItem('sidebar_expanded') === 'true';

  if (isDesktop && isDesktopExpanded) {
    $menuToggle.addClass("app-active");
    $sidebar.addClass("app-active");
    document.documentElement.classList.add("sidebar-expanded");
  } else if (isDesktop) {
    $menuToggle.removeClass("app-active");
    $sidebar.removeClass("app-active");
    document.documentElement.classList.remove("sidebar-expanded");
  } else {
    // On mobile, ensure desktop active state does not open mobile drawer on page load
    $sidebar.removeClass("app-active");
    $mobileToggle.removeClass("app-active");
    $body.removeClass("mobile-menu-open");
    document.documentElement.classList.remove("sidebar-expanded");
  }

  // === Desktop toggle ===
  $menuToggle.on("click", function () {
    $menuToggle.toggleClass("app-active");
    $sidebar.toggleClass("app-active");
    const isExpanded = $sidebar.hasClass("app-active");
    document.documentElement.classList.toggle("sidebar-expanded", isExpanded);
    try {
      localStorage.setItem("sidebar_expanded", isExpanded ? "true" : "false");
    } catch (e) {}
    document.cookie = `sidebar_expanded=${isExpanded ? "true" : "false"}; path=/; max-age=31536000; SameSite=Lax`;
  });

  // Handle responsive resize between desktop and mobile viewports
  $(window).on("resize.sidebar_state", function () {
    const isCurrentlyDesktop = window.innerWidth > 991.98;
    if (!isCurrentlyDesktop) {
      document.documentElement.classList.remove("sidebar-expanded");
      if (!$body.hasClass("mobile-menu-open")) {
        $sidebar.removeClass("app-active");
      }
    } else {
      const shouldBeExpanded = localStorage.getItem('sidebar_expanded') === 'true';
      $body.removeClass("mobile-menu-open");
      if (shouldBeExpanded) {
        $menuToggle.addClass("app-active");
        $sidebar.addClass("app-active");
        document.documentElement.classList.add("sidebar-expanded");
      } else {
        $menuToggle.removeClass("app-active");
        $sidebar.removeClass("app-active");
        document.documentElement.classList.remove("sidebar-expanded");
      }
    }
  });

  // === Mobile toggle ===
  $mobileToggle.on("click", function () {
    $mobileToggle.toggleClass("app-active");
    $sidebar.toggleClass("app-active");
    $body.toggleClass("mobile-menu-open", $sidebar.hasClass("app-active"));
  });

  // === Mobile close button ===
  $mobileClose.on("click", function () {
    $sidebar.removeClass("app-active");
    $mobileToggle.removeClass("app-active");
    $body.removeClass("mobile-menu-open");
  });

  // === Escape key to close mobile sidebar ===
  $(document).on("keyup.sidebar", function (e) {
    if (e.key === "Escape" && $sidebar.hasClass("app-active") && window.innerWidth <= 991.98) {
      $sidebar.removeClass("app-active");
      $mobileToggle.removeClass("app-active");
      $body.removeClass("mobile-menu-open");
    }
  });

  // Ensure active navigation item in sidebar accurately reflects current URL
  syncSidebarActiveNav(document, window.location.pathname);

  $menuListItems.on("click", function () {
    const link = this.querySelector('a[href]');
    if (link && link.getAttribute('href')) {
      const href = link.getAttribute('href');
      syncSidebarActiveNav(document, href);
    }

    if (window.innerWidth <= 991.98) {
      $sidebar.removeClass("app-active");
      $mobileToggle.removeClass("app-active");
      $body.removeClass("mobile-menu-open");
    }
  });

  $('[data-bs-toggle="tooltip"]').tooltip();

  // Alert auto-dismiss with hover/focus pause and Turbo Stream support
  function dismissAlertElement(alertEl) {
    if (!alertEl || alertEl.dataset.dismissing === "true") return;
    alertEl.dataset.dismissing = "true";
    if (alertEl._dismissTimer) {
      clearTimeout(alertEl._dismissTimer);
      alertEl._dismissTimer = null;
    }
    $(alertEl).fadeOut(350, function () {
      $(this).remove();
    });
  }

  function initAlertElement(alertEl) {
    if (!alertEl || alertEl.dataset.alertInitialized === "true") return;
    alertEl.dataset.alertInitialized = "true";

    const parsedDelay = parseInt(alertEl.dataset.dismissDelay || "", 10);
    const delay = Number.isFinite(parsedDelay) && parsedDelay > 0
      ? parsedDelay
      : (alertEl.classList.contains("custom_tfh_alert--undoable") ? 8500 : 5000);

    const scheduleDismiss = (ms) => {
      if (alertEl._dismissTimer) clearTimeout(alertEl._dismissTimer);
      alertEl._dismissTimer = setTimeout(() => dismissAlertElement(alertEl), ms);
    };

    const pauseDismiss = () => {
      if (alertEl._dismissTimer) {
        clearTimeout(alertEl._dismissTimer);
        alertEl._dismissTimer = null;
      }
    };

    const resumeDismiss = () => {
      if (alertEl.dataset.dismissing === "true") return;
      if (alertEl.matches(":hover") || alertEl.contains(document.activeElement)) return;
      scheduleDismiss(2500);
    };

    alertEl.addEventListener("mouseenter", pauseDismiss);
    alertEl.addEventListener("mouseleave", resumeDismiss);
    alertEl.addEventListener("focusin", pauseDismiss);
    alertEl.addEventListener("focusout", resumeDismiss);

    const closeBtn = alertEl.querySelector(".tfh-alert-close");
    if (closeBtn) {
      closeBtn.addEventListener("click", () => dismissAlertElement(alertEl));
    }

    const undoForm = alertEl.querySelector(".tfh-undo-form");
    if (undoForm) {
      undoForm.addEventListener("submit", () => {
        pauseDismiss();
        const btn = undoForm.querySelector("button[type='submit'], .tfh-undo-btn");
        if (btn) {
          btn.disabled = true;
          const labelSpan = btn.querySelector("span");
          if (labelSpan) labelSpan.textContent = "Undoing...";
        }
      });
    }

    scheduleDismiss(delay);
  }

  function setupAlertDismissal() {
    document.querySelectorAll(".custom_tfh_alert").forEach(initAlertElement);

    const container = document.getElementById("flash_messages_container");
    if (container && !container.dataset.observerBound) {
      container.dataset.observerBound = "true";
      const observer = new MutationObserver((mutations) => {
        mutations.forEach((mutation) => {
          mutation.addedNodes.forEach((node) => {
            if (node.nodeType !== Node.ELEMENT_NODE) return;
            if (node.classList.contains("custom_tfh_alert")) {
              initAlertElement(node);
            } else {
              node.querySelectorAll(".custom_tfh_alert").forEach(initAlertElement);
            }
          });
        });
      });
      observer.observe(container, { childList: true, subtree: true });
    }
  }

  setupAlertDismissal();

  window.showUndoFlashMessage = function (message, undoToken, undoLabel = "Undo") {
    const container = document.getElementById("flash_messages_container");
    if (!container) return;

    container.replaceChildren();

    const alertEl = document.createElement("div");
    const hasUndo = Boolean(undoToken);
    alertEl.className = "custom_tfh_alert" + (hasUndo ? " custom_tfh_alert--undoable" : "") + " alert alert-dismissible show d-flex align-items-center gap-2";
    alertEl.setAttribute("role", "alert");
    alertEl.setAttribute("data-dismiss-delay", hasUndo ? "8500" : "5000");

    const icon = document.createElement("i");
    icon.className = "fa-solid fa-circle-check flex-shrink-0 alert_text_success";
    icon.setAttribute("aria-hidden", "true");
    alertEl.appendChild(icon);

    const body = document.createElement("div");
    body.className = "tfh-alert-body flex-grow-1";
    const span = document.createElement("span");
    span.textContent = String(message || "");
    body.appendChild(span);
    alertEl.appendChild(body);

    if (hasUndo) {
      const form = document.createElement("form");
      form.method = "post";
      form.action = "/undo";
      form.className = "tfh-undo-form";
      form.setAttribute("data-turbo", "false");

      const csrfMeta = document.querySelector('meta[name="csrf-token"]');
      if (csrfMeta && csrfMeta.content) {
        const csrfInput = document.createElement("input");
        csrfInput.type = "hidden";
        csrfInput.name = "authenticity_token";
        csrfInput.value = csrfMeta.content;
        form.appendChild(csrfInput);
      }

      const tokenInput = document.createElement("input");
      tokenInput.type = "hidden";
      tokenInput.name = "token";
      tokenInput.value = String(undoToken);
      form.appendChild(tokenInput);

      const undoBtn = document.createElement("button");
      undoBtn.type = "submit";
      undoBtn.className = "tfh-undo-btn";

      const undoIcon = document.createElement("i");
      undoIcon.className = "fa-solid fa-rotate-left";
      undoIcon.setAttribute("aria-hidden", "true");
      undoBtn.appendChild(undoIcon);

      const labelEl = document.createElement("span");
      labelEl.textContent = String(undoLabel || "Undo");
      undoBtn.appendChild(labelEl);

      form.appendChild(undoBtn);
      alertEl.appendChild(form);
    }

    const closeBtn = document.createElement("button");
    closeBtn.type = "button";
    closeBtn.className = "tfh-alert-close";
    closeBtn.setAttribute("aria-label", "Dismiss notification");
    const closeIcon = document.createElement("i");
    closeIcon.className = "fa-solid fa-xmark";
    closeIcon.setAttribute("aria-hidden", "true");
    closeBtn.appendChild(closeIcon);
    alertEl.appendChild(closeBtn);

    container.appendChild(alertEl);
    initAlertElement(alertEl);
  };

  // Zoom link
  $('.zoom-link').off('click.zoom').on('click.zoom', function (e) {
    e.preventDefault();
    const imgUrl = $(this).data('img-url');
    $('#modalImage').attr('src', imgUrl);

    const myModal = new bootstrap.Modal(document.getElementById('imageModal'));
    myModal.show();
  });

  // Currency formatting
  const $inputs = $('[data-behavior="currency-format"]');

  function formatWithCommas(value) {
    if (!value) return "";

    let parts = value.split(".");
    let integerPart = parts[0];
    let decimalPart = parts.length > 1 ? "." + parts[1] : "";

    integerPart = integerPart.replace(/\B(?=(\d{3})+(?!\d))/g, ",");
    return integerPart + decimalPart;
  }

  $inputs.off("input.currency").on("input.currency", function () {
    let $this = $(this);
    let val = $this.val().replace(/[^0-9.]/g, "");

    let parts = val.split(".");
    if (parts.length > 2) {
      val = parts[0] + "." + parts[1];
    }
    $this.val(formatWithCommas(val));
  });

  $inputs.off("blur.currency").on("blur.currency", function () {
    $(this).val(formatWithCommas($(this).val()));
  });

  window.showFlashMessage = function (message, type = "danger") {
    $('.custom_tfh_alert').remove();

    let messages = message.split(/<br\s*\/?>/i).map(m => m.trim()).filter(Boolean);
    let messageHtml;

    if (messages.length > 1) {
      messageHtml = `<div class="mb-0">${messages.map(m => `<div>${m}</div>`).join("")}</div>`;
    } else {
      messageHtml = `<span>${messages[0]}</span>`;
    }

    const flashHtml = `
            <div class="custom_tfh_alert alert alert-dismissible show d-flex align-items-start"
                role="alert"
                style="position: fixed; top: 70px; right: 20px; z-index: 100010; max-width: 400px; word-wrap: break-word; overflow-wrap: break-word;">
                <i class="fa-solid fa-circle-exclamation me-2 mt-1 alert_text_${type}"></i>
                <div style="min-width: 0; word-wrap: break-word; overflow-wrap: break-word;">
                    ${messageHtml}
                </div>
            </div>
        `;
    $('body').prepend(flashHtml);

    setTimeout(function () {
      $('.custom_tfh_alert').fadeOut(500, function () {
        $(this).remove();
      });
    }, 5000);
  };

  $('div.dataTables_filter input').each(function () {
    if (!$(this).attr('placeholder')) {
      $(this).attr('placeholder', 'Search...');
    }
    $(this).addClass('form-control form-control-sm');
  });
  $('div.dataTables_length select').addClass('form-select form-select-sm');

  $('.dataTables_wrapper [class*="col-sm-"], .dataTables_wrapper [class*="col-md-"], .dataTables_wrapper [class*="col-12"]').each(function () {
    let current = $(this).attr('class');

    // Replace col-sm-* and col-md-* with col-*
    current = current
      .replace(/\bcol-sm-/g, 'col-')
      .replace(/\bcol-md-/g, 'col-');

    // If both col-6 and col-12 exist, remove col-12
    if (/\bcol-6\b/.test(current) && /\bcol-12\b/.test(current)) {
      current = current.replace(/\bcol-12\b/g, '');
    }

    // Clean extra spaces
    current = current.replace(/\s+/g, ' ').trim();

    $(this).attr('class', current);
  });

  // When a tab becomes visible, recalc the datatable layout
  $(document).off('shown.bs.tab.dt').on('shown.bs.tab.dt', '[data-bs-toggle="tab"]', function (e) {
    $.fn.dataTable
      .tables({ visible: true, api: true })
      .columns.adjust()
      .responsive.recalc();
  });
}

function runPageInitialization() {
  window.isNavigatingConfirmed = false;
  window.isUnsavedModalActive = false;
  window.pendingNavigation = null;

  // Skip heavy DataTables and module initialization on transient Turbo cache previews
  if (document.documentElement.hasAttribute('data-turbo-preview')) {
    const metaTheme = document.querySelector('meta[name="user-theme"]')?.getAttribute('content');
    const docTheme = document.documentElement.getAttribute('data-theme');
    const savedTheme = metaTheme || docTheme || 'light';
    updateThemeUI(savedTheme);
    return;
  }

  // Prevent redundant back-to-back initialization on the same DOM (e.g. DOMContentLoaded + turbo:load or turbo:render + turbo:load)
  if (document.body && document.body.dataset.appInitialized === 'true') {
    return;
  }
  if (document.body) {
    document.body.dataset.appInitialized = 'true';
  }

  // Clear any cached company selector state on page load to ensure fresh data
  const input = document.getElementById('company_search_input');
  if (input) {
    input.dataset.loadedDefault = "false";
  }

  initApplication();
  loadPageSpecificModules();
  if (typeof window.initEditProfile === 'function') {
    window.initEditProfile();
  }

  // Force full reload for companies page to prevent cache issues
  if (window.location.pathname.includes("/companies")) {
    const companyForm = document.getElementById('company-form');
    if (companyForm) {
      // Remove any cached form data
      companyForm.reset();
      // Re-enable submit buttons
      const submitBtns = companyForm.querySelectorAll('.update-company-btn, #update-company-btn');
      submitBtns.forEach(function(btn) {
        btn.disabled = false;
      });
    }
  }
}

// On Turbo visit initiation, immediately reflect target page in sidebar
document.addEventListener("turbo:visit", (event) => {
  const targetUrl = event.detail?.url;
  if (targetUrl) {
    syncSidebarActiveNav(document, targetUrl);
  }
});

// Bind to Turbo Load
document.addEventListener("turbo:load", () => {
  syncSidebarActiveNav(document, window.location.pathname);
  runPageInitialization();
});
// Ensure incoming pages during Turbo navigation preserve active theme and correct sidebar active item without flashing
document.addEventListener("turbo:before-render", (event) => {
  const newBody = event.detail && event.detail.newBody;
  if (newBody && newBody.dataset) {
    delete newBody.dataset.appInitialized;
  }
  const currentPath = window.location.pathname;
  if (newBody) {
    syncSidebarActiveNav(newBody, currentPath);
  }
  syncSidebarActiveNav(document, currentPath);

  const incomingTheme = newBody?.getAttribute('data-theme') || document.documentElement.getAttribute('data-theme') || 'light';
  document.documentElement.setAttribute('data-theme', incomingTheme);
  document.documentElement.setAttribute('data-bs-theme', incomingTheme);

  const metaThemeTag = document.querySelector('meta[name="user-theme"]');
  if (metaThemeTag) {
    metaThemeTag.setAttribute('content', incomingTheme);
  }

  // Preserve desktop sidebar state on incoming page before render
  const isDesktop = window.innerWidth > 991.98;
  const isDesktopExpanded = localStorage.getItem('sidebar_expanded') === 'true';

  if (isDesktop && isDesktopExpanded) {
    document.documentElement.classList.add('sidebar-expanded');
    if (newBody) {
      newBody.querySelector('.app-sidebar')?.classList.add('app-active');
      newBody.querySelector('#desktop_menu_toggle')?.classList.add('app-active');
    }
  } else if (isDesktop) {
    document.documentElement.classList.remove('sidebar-expanded');
    if (newBody) {
      newBody.querySelector('.app-sidebar')?.classList.remove('app-active');
      newBody.querySelector('#desktop_menu_toggle')?.classList.remove('app-active');
    }
  } else {
    // On mobile, never auto-expand sidebar on page navigation
    document.documentElement.classList.remove('sidebar-expanded');
    if (newBody) {
      newBody.querySelector('.app-sidebar')?.classList.remove('app-active');
      newBody.querySelector('#mobile_menu_toggle')?.classList.remove('app-active');
      newBody.classList.remove('mobile-menu-open');
    }
  }

  if (newBody) {
    updateDynamicElementsForTheme(incomingTheme, newBody);
  }
});

// Specifically handle Turbo render (e.g. 422 form validation errors)
document.addEventListener("turbo:render", () => {
  syncSidebarActiveNav(document, window.location.pathname);
  runPageInitialization();
});
// Also bind to DOMContentLoaded for initial non-Turbo load if any
document.addEventListener("DOMContentLoaded", () => {
  syncSidebarActiveNav(document, window.location.pathname);
  runPageInitialization();
});

// History traversal and popstate
window.addEventListener("popstate", () => {
  syncSidebarActiveNav(document, window.location.pathname);
});
window.addEventListener("pageshow", () => {
  syncSidebarActiveNav(document, window.location.pathname);
});

// Clear cached data on logout
document.addEventListener("turbo:before-fetch-request", (event) => {
  const url = event.detail.url?.toString();
  if (url && url.includes("/users/sign_out")) {
    try {
      localStorage.removeItem('user_theme');
      localStorage.removeItem('sidebar_expanded');
    } catch (e) {}
    document.cookie = "user_theme=; path=/; max-age=0; SameSite=Lax";
    document.cookie = "sidebar_expanded=; path=/; max-age=0; SameSite=Lax";
    if (typeof Turbo !== 'undefined' && Turbo.cache && typeof Turbo.cache.clear === 'function') {
      Turbo.cache.clear();
    }
    // Clear company selector cached state
    const input = document.getElementById('company_search_input');
    if (input) {
      input.dataset.loadedDefault = "false";
    }
    // Clear dropdown
    const dropdown = document.getElementById('company_search_dropdown');
    if (dropdown) {
      dropdown.innerHTML = '';
    }
    // Clear hidden input
    const hiddenInput = document.getElementById('recipient_company_id');
    if (hiddenInput) {
      hiddenInput.value = '';
    }
    // Clear sessionStorage data that might persist
    sessionStorage.clear();
  }
});

// Reload visible server-side DataTables when a page is restored from bfcache
window.addEventListener('pageshow', function (event) {
  if (event.persisted) {
    const companyForm = document.getElementById('company-form');
    if (companyForm) {
      companyForm.reset();
      const imagePreview = companyForm.querySelector('#image-preview');
      if (imagePreview && imagePreview.dataset.defaultSrc) {
        imagePreview.src = imagePreview.dataset.defaultSrc;
      }
      const fileInput = companyForm.querySelector('#profile_image_input');
      if (fileInput) {
        fileInput.value = '';
      }
    }
  }
  if (!event.persisted) return;
  if (typeof $ === 'undefined' || !$.fn.DataTable) return;

  $.fn.dataTable.tables({ api: true }).every(function () {
    if (this.ajax) {
      this.ajax.reload(null, false);
    }
  });
});

// Global Teardown for DataTables and Modals to fix Turbo Caching issues
document.addEventListener("turbo:before-cache", function () {
  window.isNavigatingConfirmed = false;
  window.isUnsavedModalActive = false;
  window.pendingNavigation = null;
  if (document.body && document.body.dataset) {
    delete document.body.dataset.appInitialized;
  }
  syncSidebarActiveNav(document, window.location.pathname);
  const confirmModal = document.getElementById('turboConfirmModal');
  if (confirmModal) {
    confirmModal.remove();
  }
  document.querySelectorAll('.modal-backdrop').forEach(el => el.remove());
  document.body.classList.remove('modal-open');
  document.body.style.removeProperty('overflow');
  document.body.style.removeProperty('padding-right');

  // Reset and hide all bulk action bars and checkboxes before caching
  document.querySelectorAll('.invoice-bulk-bar, .tax-submissions-bulk-bar, .locations-bulk-bar, .subscriptions-bulk-bar, .notification-bulk-bar, [id^="bulk_action_bar_"]').forEach(el => {
    el.classList.add('d-none');
    const countSpan = el.querySelector('.selected-count');
    if (countSpan) countSpan.textContent = '0';
  });
  document.querySelectorAll('.master-bulk-checkbox, .invoice-master-checkbox, .subscription-master-checkbox, .location-master-checkbox, .table-header-checkbox, [id^="master_bulk_"], [id^="header_checkbox_"], #master_select_all').forEach(cb => {
    cb.checked = false;
    cb.indeterminate = false;
  });
  document.querySelectorAll('.invoice-row-checkbox, .subscription-row-checkbox, .location-row-checkbox, .submission-row-checkbox, .notification-select-checkbox').forEach(cb => {
    cb.checked = false;
  });
  document.querySelectorAll('.row-selected, .table-active').forEach(row => {
    row.classList.remove('row-selected', 'table-active');
  });

  if (typeof $ !== 'undefined' && $.fn.DataTable) {
    $('.dataTable, .submissionsTable, #taxSubmissionsTableActive, #taxSubmissionsTableArchived').each(function () {
      if ($.fn.DataTable.isDataTable(this)) {
        const dt = $(this).DataTable();
        if (dt) dt.destroy();
      }
    });
  }

  const companyForm = document.getElementById('company-form');
  if (companyForm) {
    companyForm.reset();
    const imagePreview = companyForm.querySelector('#image-preview');
    if (imagePreview && imagePreview.dataset.defaultSrc) {
      imagePreview.src = imagePreview.dataset.defaultSrc;
    }
    const fileInput = companyForm.querySelector('#profile_image_input');
    if (fileInput) {
      fileInput.value = '';
    }
  }
});

// Refresh form authenticity token when page is restored from cache
document.addEventListener("turbo:load", function () {
  const companyForm = document.getElementById('company-form');
  if (companyForm) {
    // Get a fresh CSRF token from meta tag
    const csrfToken = document.querySelector('meta[name="csrf-token"]')?.getAttribute('content');
    if (csrfToken) {
      const tokenInput = companyForm.querySelector('input[name="authenticity_token"]');
      if (tokenInput) {
        tokenInput.value = csrfToken;
      }
    }
  }
});

// Prefetch page modules on link hover for faster navigation
let prefetchTimeout;
document.addEventListener('mouseover', function (e) {
  const link = e.target.closest('a[href^="/"]');
  if (!link || link.href.includes('#') || link.dataset.prefetched) return;

  clearTimeout(prefetchTimeout);
  prefetchTimeout = setTimeout(() => {
    // Don't prefetch external links or data: urls
    if (link.origin !== window.location.origin) return;

    // Mark as prefetched to avoid duplicate work
    link.dataset.prefetched = 'true';

    // Prefetch the page module based on path
    const path = new URL(link.href).pathname;
    if (path.includes('/invoices/new') || path.includes('/invoices/') && path.includes('/edit')) {
      // Prefetch invoice form module
      import(/* webpackPrefetch: true */ './invoice');
    }
  }, 100);
}, { passive: true });

// ==========================================================================
// INTEGRATED SIDEBAR HEADER: COMMAND PALETTE & THEME TOGGLE
// ==========================================================================

// 1. Command Palette Keyboard Shortcut (Ctrl+K / Cmd+K)
document.addEventListener('keydown', function (e) {
  if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'k') {
    e.preventDefault();
    const modalEl = document.getElementById('commandPaletteModal');
    if (modalEl && typeof bootstrap !== 'undefined') {
      const modal = bootstrap.Modal.getOrCreateInstance(modalEl);
      modal.toggle();
    }
  }
});

document.addEventListener('DOMContentLoaded', function () {
  setupCommandPalette();
  setupHeaderThemeToggle();
});

document.addEventListener('turbo:load', function () {
  setupCommandPalette();
  setupHeaderThemeToggle();
});

function setupHeaderThemeToggle() {
  const headerThemeBtn = document.getElementById('header_theme_toggle');
  if (!headerThemeBtn) return;

  headerThemeBtn.onclick = function (e) {
    e.preventDefault();
    e.stopPropagation();
    const mainToggle = document.getElementById('theme_toggle_btn');
    if (mainToggle) {
      mainToggle.click();
    } else {
      handleThemeToggle(e);
    }
  };
}

function setupCommandPalette() {
  const modalEl = document.getElementById('commandPaletteModal');
  const inputEl = document.getElementById('command_palette_input');
  if (!modalEl || !inputEl) return;

  modalEl.addEventListener('shown.bs.modal', function () {
    inputEl.value = '';
    inputEl.focus();
    filterCommandItems('');
  });

  inputEl.removeEventListener('input', handleCommandInput);
  inputEl.addEventListener('input', handleCommandInput);
}

function handleCommandInput(e) {
  filterCommandItems(e.target.value);
}

function filterCommandItems(query) {
  const items = document.querySelectorAll('#command_palette_results .command-item');
  const q = query.toLowerCase().trim();

  items.forEach(item => {
    const text = item.textContent.toLowerCase();
    if (!q || text.includes(q)) {
      item.classList.remove('d-none');
    } else {
      item.classList.add('d-none');
    }
  });
}

// Lazy-hydrate deferred modal PDF embeds and images only when a modal is opened
function hydrateLazyModalMedia(container) {
  if (!container) return;
  container.querySelectorAll('embed[data-src], img[data-src]').forEach(el => {
    const deferredSrc = el.getAttribute('data-src');
    if (deferredSrc && !el.getAttribute('src')) {
      el.setAttribute('src', deferredSrc);
    }
    el.removeAttribute('data-src');
  });
}

document.addEventListener('show.bs.modal', function (e) {
  hydrateLazyModalMedia(e.target);
});

document.addEventListener('click', function (e) {
  const trigger = e.target.closest('[data-bs-toggle="modal"][data-bs-target]');
  if (!trigger) return;
  const targetSelector = trigger.getAttribute('data-bs-target');
  if (!targetSelector) return;
  try {
    const modalEl = document.querySelector(targetSelector);
    hydrateLazyModalMedia(modalEl);
  } catch (err) {}
});

// Smart Back Button Navigation Handler
document.addEventListener('click', function (e) {
  const backBtn = e.target.closest('a.btn-back, a[data-behavior="back-button"]');
  if (!backBtn) return;

  // Ignore if user used modifier keys (Cmd/Ctrl+click to open in new tab)
  if (e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
  if (backBtn.target === '_blank') return;

  // If form has unsaved changes and confirmation hasn't occurred yet, let dirty form handler manage it
  if (window.hasUnsavedChanges && window.hasUnsavedChanges() && !window.isNavigatingConfirmed) return;

  const rawHref = (backBtn.getAttribute('href') || '').trim();
  const hasExplicitHref =
    rawHref !== '' &&
    rawHref !== '#' &&
    !rawHref.toLowerCase().startsWith('javascript:');

  // When the server rendered an explicit back destination (e.g. session[:..._back_url]),
  // navigate directly to that URL rather than calling history.back(), which can loop
  // through intermediate post-action redirects on the current page.
  if (hasExplicitHref) {
    try {
      const targetUrl = new URL(backBtn.href, window.location.origin);
      const currentUrl = new URL(window.location.href);
      if (targetUrl.pathname !== currentUrl.pathname || targetUrl.search !== currentUrl.search) {
        return;
      }
    } catch (err) {
      return;
    }
  }

  const referrer = document.referrer;
  const isInternalReferrer = referrer && referrer.includes(window.location.host);
  const isAuthPage = referrer && (
    referrer.includes('/users/sign_in') ||
    referrer.includes('/users/sign_up') ||
    referrer.includes('/users/password')
  );

  // Fallback to history.back() only when no distinct href target was provided
  if (window.history.length > 1 && isInternalReferrer && !isAuthPage) {
    e.preventDefault();
    window.history.back();
  }
});

// Unobtrusive Announcement Composer Toggle on /messages/announcements
document.addEventListener('click', function (e) {
  const toggleBtn = e.target.closest('[data-toggle-announcement-composer], [data-open-announcement-composer]');
  if (toggleBtn) {
    const composer = document.getElementById('new_announcement_composer');
    if (composer) {
      e.preventDefault();
      const shouldOpen = toggleBtn.hasAttribute('data-open-announcement-composer') || composer.classList.contains('d-none');
      composer.classList.toggle('d-none', !shouldOpen);
      if (shouldOpen) {
        const titleInput = document.getElementById('announcement_title');
        if (titleInput) titleInput.focus();
      }
    }
    return;
  }

  const closeBtn = e.target.closest('[data-close-announcement-composer]');
  if (closeBtn) {
    const box = document.getElementById('new_announcement_composer');
    if (box) {
      e.preventDefault();
      box.classList.add('d-none');
    }
  }
});





