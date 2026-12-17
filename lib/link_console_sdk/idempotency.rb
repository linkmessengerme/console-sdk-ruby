# frozen_string_literal: true

require "digest"

require "securerandom"

# Link Console SDK namespace (see link_console_sdk.rb).
module LinkConsole
  # Idempotency-Key helpers.
  module Idempotency
    KEY_PATTERN = /\A[A-Za-z0-9_\-:]{1,255}\z/

    module_function

    # A random UUIDv4 (crypto RNG), valid as an Idempotency-Key.
    def new_key
      SecureRandom.uuid
    end

    # A deterministic key for an external id: "ext-" plus the first 40 lowercase hex characters of the SHA-256 of
    # the UTF-8 external id.
    def from_external_id(external_id)
      "ext-#{Digest::SHA256.hexdigest(external_id.to_s.dup.force_encoding(Encoding::UTF_8))[0, 40]}"
    end

    # Whether +key+ (trimmed) is 1-255 letters, digits, underscore, dash or colon.
    def valid?(key)
      key = Internal::Text.utf8(key)
      !key.nil? && key.strip.match?(KEY_PATTERN)
    end

    # @api private
    # Returns the trimmed caller key, or a generated one when blank. Raises
    # ValidationError with +message+ (default: the 1-+max_length+ rule).
    def resolve(key, max_length: 255, message: nil)
      text = key.nil? ? "" : Internal::Text.utf8(key.to_s)&.strip
      text = new_key if text && text.empty?
      unless text && text.length <= max_length && valid?(text)
        raise ValidationError, message || "idempotency key must be 1-#{max_length} characters and contain only " \
                                          "letters, digits, underscore, dash or colon"
      end
      text
    end
  end

  # Returns a new random idempotency key (UUIDv4).
  def self.new_idempotency_key
    Idempotency.new_key
  end

  # Retry policy for retry-safe calls (seconds).
  RetryConfig = Struct.new(:max_retries, :initial_backoff, :max_backoff, keyword_init: true) do
    def initialize(max_retries: 2, initial_backoff: 0.1, max_backoff: 2.0)
      super
    end

    # A policy that never retries.
    def self.none
      new(max_retries: 0)
    end

    # @api private
    def normalized
      self.class.new(
        max_retries: [max_retries.to_i, 0].max,
        initial_backoff: initial_backoff.is_a?(Numeric) && initial_backoff.positive? ? initial_backoff : 0.1,
        max_backoff: max_backoff.is_a?(Numeric) && max_backoff.positive? ? max_backoff : 2.0
      ).freeze
    end
  end
end
