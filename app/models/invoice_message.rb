# frozen_string_literal: true

class InvoiceMessage < ApplicationRecord
  MAX_BODY_LENGTH = 2000
  MAX_ATTACHMENTS = 5
  MAX_ATTACHMENT_BYTES = 10.megabytes
  ROLES = %w[sender recipient].freeze

  ALLOWED_ATTACHMENT_TYPES = {
    ".pdf"  => %w[application/pdf],
    ".jpg"  => %w[image/jpeg],
    ".jpeg" => %w[image/jpeg],
    ".png"  => %w[image/png],
    ".webp" => %w[image/webp],
    ".gif"  => %w[image/gif],
    ".csv"  => %w[text/csv text/plain],
    ".txt"  => %w[text/plain]
  }.freeze

  CANONICAL_TEXT_TYPES = {
    ".csv" => "text/csv",
    ".txt" => "text/plain"
  }.freeze

  PREVIEWABLE_IMAGE_CONTENT_TYPES = %w[image/jpeg image/png image/webp image/gif].freeze

  # Disallowed active/markup prefixes for plain-text uploads (.txt / .csv)
  DISALLOWED_TEXT_SIGNATURES = [
    /\A\s*<!doctype\s+html/i,
    /\A\s*<html[\s>]/i,
    /\A\s*<svg[\s>]/i,
    /\A\s*<script[\s>]/i,
    /\A\s*<\?xml/i,
    /\A\s*<\?php/i
  ].freeze

  belongs_to :invoice
  belongs_to :user, optional: true
  has_many_attached :attachments

  before_validation :normalize_fields

  validates :sender_role, inclusion: { in: ROLES }
  validates :author_name, presence: true, length: { maximum: 150 }
  validates :author_company_name, length: { maximum: 200 }, allow_blank: true
  validates :body,
            length: {
              maximum: MAX_BODY_LENGTH,
              too_long: "is too long (maximum is %{count} characters)"
            }
  validate :body_or_attachments_present
  validate :validate_attachments, if: :attachments_changing?

  scope :chronological, -> { order(created_at: :asc, id: :asc) }

  # Validates an ActionDispatch::Http::UploadedFile (or Rack upload) against the strict
  # extension allow-list, size bounds, and magic-byte content signature before attaching.
  # Returns [true, { filename:, content_type: }] on success, or [false, error_message] on failure.
  #
  # TODO(security): Integrate sandboxed antivirus/malware scanning prior to permanent storage.
  # TODO(security): Consider Content Disarm & Reconstruction (CDR) for uploaded PDFs to strip active scripts.
  def self.validate_uploaded_file(uploaded_file)
    unless uploaded_file.respond_to?(:original_filename) && uploaded_file.respond_to?(:tempfile)
      return [ false, "Invalid file upload." ]
    end

    safe_name = sanitize_filename(uploaded_file.original_filename)
    return [ false, "Uploaded file must have a valid filename." ] if safe_name.blank?

    ext = File.extname(safe_name).downcase
    allowed_mimes = ALLOWED_ATTACHMENT_TYPES[ext]
    unless allowed_mimes
      return [ false, "#{safe_name}: unsupported file type. Allowed formats: PDF, JPG, PNG, WebP, GIF, CSV, TXT." ]
    end

    io = uploaded_file.tempfile
    size = uploaded_file.respond_to?(:size) ? uploaded_file.size.to_i : io.size.to_i
    if size <= 0
      return [ false, "#{safe_name}: file is empty." ]
    end
    if size > MAX_ATTACHMENT_BYTES
      return [ false, "#{safe_name}: exceeds the #{MAX_ATTACHMENT_BYTES / 1.megabyte} MB file size limit." ]
    end

    detected_mime = sniff_magic_mime(io)

    if CANONICAL_TEXT_TYPES.key?(ext)
      unless valid_plain_text_upload?(io, detected_mime)
        return [ false, "#{safe_name}: file content does not match a valid #{ext.delete('.').upcase} text file." ]
      end
      canonical_mime = CANONICAL_TEXT_TYPES[ext]
    else
      unless allowed_mimes.include?(detected_mime)
        return [ false, "#{safe_name}: file content does not match its #{ext.delete('.').upcase} extension." ]
      end
      canonical_mime = detected_mime
    end

    [ true, { filename: safe_name, content_type: canonical_mime } ]
  end

  def self.sanitize_filename(raw_name)
    cleaned = File.basename(raw_name.to_s.tr("\\", "/"))
      .delete("\u0000")
      .gsub(/[\r\n]/, "")
      .strip
    cleaned = cleaned.sub(/\A\.+/, "")
    return "" if cleaned.blank?

    ext = File.extname(cleaned)
    stem = File.basename(cleaned, ext).gsub(/[^\w.\- ()]/, "_").strip
    stem = "attachment" if stem.blank?
    "#{stem[0, 120]}#{ext.downcase[0, 16]}"
  end

  def self.sniff_magic_mime(io)
    io.rewind if io.respond_to?(:rewind)
    # Identify strictly from file magic bytes (never pass filename or client-declared type)
    Marcel::MimeType.for(io)
  ensure
    io.rewind if io.respond_to?(:rewind)
  end

  def self.valid_plain_text_upload?(io, detected_mime)
    # Marcel returns application/octet-stream for plain text without binary magic headers
    return false unless %w[application/octet-stream text/plain text/csv].include?(detected_mime)

    io.rewind if io.respond_to?(:rewind)
    sample = io.read(8192).to_s
    return false if sample.include?("\x00")

    utf8_sample = sample.dup.force_encoding(Encoding::UTF_8)
    return false unless utf8_sample.valid_encoding?

    DISALLOWED_TEXT_SIGNATURES.none? { |pattern| utf8_sample.match?(pattern) }
  ensure
    io.rewind if io.respond_to?(:rewind)
  end

  def self.previewable_image_content_type?(content_type)
    PREVIEWABLE_IMAGE_CONTENT_TYPES.include?(content_type.to_s.downcase)
  end

  def sender?
    sender_role == "sender"
  end

  def recipient?
    sender_role == "recipient"
  end

  def role_label
    sender? ? "Sender" : "Recipient"
  end

  def display_author_name
    author_name.presence || user&.display_name.presence || "Deleted User"
  end

  def display_company_name
    author_company_name.presence
  end

  def author_initials
    source = display_company_name.presence || display_author_name
    words = source.to_s.scan(/[[:alnum:]]+/)
    initials = if words.size >= 2
                 "#{words[0][0]}#{words[1][0]}"
               elsif words.size == 1
                 words[0][0, 2]
               else
                 "?"
               end
    initials.upcase
  end

  private

  def normalize_fields
    self.author_name = author_name.to_s.delete("\u0000").strip if author_name
    self.author_company_name = author_company_name.to_s.delete("\u0000").strip.presence if author_company_name
    self.body = body.to_s.delete("\u0000").gsub("\r\n", "\n").gsub("\r", "\n").strip
  end

  def attachments_changing?
    attachment_changes["attachments"].present?
  end

  def has_any_attachments?
    attachments.attached? || (attachment_changes["attachments"]&.attachables&.any? || false)
  end

  def body_or_attachments_present
    return if body.present? || has_any_attachments?

    errors.add(:body, "cannot be blank")
  end

  def validate_attachments
    blobs = attachments.blobs
    if blobs.size > MAX_ATTACHMENTS
      errors.add(:attachments, "cannot exceed #{MAX_ATTACHMENTS} files per message")
      return
    end

    blobs.each do |blob|
      safe_name = self.class.sanitize_filename(blob.filename.to_s)
      ext = File.extname(safe_name).downcase
      allowed_mimes = ALLOWED_ATTACHMENT_TYPES[ext]

      if safe_name.blank? || allowed_mimes.nil?
        errors.add(:attachments, "#{safe_name.presence || 'File'}: unsupported file type")
        next
      end

      if blob.byte_size.to_i <= 0
        errors.add(:attachments, "#{safe_name}: file is empty")
      elsif blob.byte_size.to_i > MAX_ATTACHMENT_BYTES
        errors.add(:attachments, "#{safe_name}: exceeds #{MAX_ATTACHMENT_BYTES / 1.megabyte} MB limit")
      end

      unless allowed_mimes.include?(blob.content_type.to_s)
        errors.add(:attachments, "#{safe_name}: file content does not match allowed type")
      end
    end
  end
end
