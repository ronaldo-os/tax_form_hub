# frozen_string_literal: true

module MailerHelper
  EMAIL_ACCENTS = {
    primary: {
      bar: nil,
      dot: "#0284c7",
      label_text: "#0369a1",
      badge_bg: "#f0f9ff",
      badge_border: "#e0f2fe",
      badge_text: "#0369a1",
      button_bg: "#0284c7"
    },
    success: {
      bar: nil,
      dot: "#059669",
      label_text: "#047857",
      badge_bg: "#ecfdf5",
      badge_border: "#d1fae5",
      badge_text: "#047857",
      button_bg: "#059669"
    },
    warning: {
      bar: nil,
      dot: "#d97706",
      label_text: "#b45309",
      badge_bg: "#fffbeb",
      badge_border: "#fef3c7",
      badge_text: "#b45309",
      button_bg: "#0284c7"
    },
    danger: {
      bar: "#dc2626",
      dot: "#dc2626",
      label_text: "#b91c1c",
      badge_bg: "#fef2f2",
      badge_border: "#fecaca",
      badge_text: "#b91c1c",
      button_bg: "#dc2626"
    }
  }.freeze

  CALLOUT_TONES = {
    neutral: {
      bg: "#ffffff",
      border: nil,
      accent: "#cbd5e1",
      title: "#4b5563",
      text: "#4b5563"
    },
    info: {
      bg: "#ffffff",
      border: nil,
      accent: "#94a3b8",
      title: "#374151",
      text: "#4b5563"
    },
    warning: {
      bg: "#ffffff",
      border: nil,
      accent: "#d97706",
      title: "#92400e",
      text: "#4b5563"
    },
    danger: {
      bg: "#fef2f2",
      border: "#fecaca",
      accent: "#dc2626",
      title: "#991b1b",
      text: "#991b1b"
    }
  }.freeze

  CURRENCY_SYMBOLS = {
    "PHP" => "₱",
    "USD" => "$",
    "EUR" => "€",
    "GBP" => "£",
    "JPY" => "¥"
  }.freeze

  def email_accent_palette(key = :primary)
    EMAIL_ACCENTS.fetch(key.to_s.to_sym, EMAIL_ACCENTS[:primary])
  end

  def email_callout_palette(tone = :neutral)
    CALLOUT_TONES.fetch(tone.to_s.to_sym, CALLOUT_TONES[:neutral])
  end

  def email_currency_symbol(currency)
    code = currency.to_s.upcase
    CURRENCY_SYMBOLS[code] || code.presence || "₱"
  end

  def email_format_amount(amount, currency)
    "#{email_currency_symbol(currency)}#{number_with_precision(amount.to_f, precision: 2, delimiter: ',')}"
  end

  def email_duration_label(duration)
    total_seconds = duration.to_i
    return "a limited time" if total_seconds <= 0

    if (total_seconds % 1.day.to_i).zero?
      days = total_seconds / 1.day.to_i
      "#{days} #{days == 1 ? 'day' : 'days'}"
    elsif (total_seconds % 1.hour.to_i).zero?
      hours = total_seconds / 1.hour.to_i
      "#{hours} #{hours == 1 ? 'hour' : 'hours'}"
    elsif (total_seconds % 1.minute.to_i).zero?
      minutes = total_seconds / 1.minute.to_i
      "#{minutes} #{minutes == 1 ? 'minute' : 'minutes'}"
    else
      "#{total_seconds} #{total_seconds == 1 ? 'second' : 'seconds'}"
    end
  end

  def email_expiration_timestamp(expires_at)
    return nil unless expires_at.respond_to?(:strftime)

    expires_at.in_time_zone.strftime("%b %d, %Y at %I:%M %p %Z")
  end
end
