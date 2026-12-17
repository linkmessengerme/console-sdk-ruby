# frozen_string_literal: true

module LinkConsole
  # OTP delivery (scope +otp+).
  module OTP
    # Supported locales (ISO 639-1). When no locale is given, Link detects it
    # from the phone country code.
    module Locale
      RUSSIAN = "ru"
      ENGLISH = "en"
      KAZAKH = "kk"
      UZBEK = "uz"
    end

    # Result of {Service#send_code}.
    #
    # - +template_used+: template id, or "fallback" for the built-in text (nil if not reported)
    # - +locale_used+: locale after detection/fallback (nil if not reported)
    SendResponse = Struct.new(:request_id, :phone, :status, :template_used, :locale_used, keyword_init: true)

    # +client.otp+.
    class Service
      PATH = "/sdk/v1/otp/send"
      PHONE_WITH_PLUS = /\A\+[1-9][0-9]{7,14}\z/
      PHONE_DIGITS = /\A[1-9][0-9]{7,14}\z/
      CODE = /\A[A-Za-z0-9]{4,10}\z/

      # @api private
      def initialize(transport)
        @transport = transport
      end

      # Sends a one-time code by Link message. Always sends an Idempotency-Key
      # (a UUIDv4 is generated when none is given) and retries transient
      # failures with the same key.
      #
      # @param phone [String] E.164 phone, with or without "+"
      # @param code [String] 4-10 latin letters or digits
      # @param locale [String, nil] see {Locale}
      # @param template_id [String, nil] message template id
      # @param variables [Hash{String => String}, nil] template substitutions
      # @param idempotency_key [String, nil] stable business key for retries
      # @return [SendResponse]
      def send_code(phone:, code:, locale: nil, template_id: nil, variables: nil, idempotency_key: nil)
        normalized = self.class.normalize_phone(phone)
        code = self.class.text(code, "code must be 4-10 latin letters or digits")
        raise ValidationError, "code must be 4-10 latin letters or digits" unless code.match?(CODE)

        key = Idempotency.resolve(idempotency_key)
        body = { "phone" => normalized, "code" => code }
        locale = self.class.text(locale, "locale must be valid UTF-8")
        template_id = self.class.text(template_id, "template_id must be valid UTF-8")
        body["locale"] = locale unless locale.empty?
        body["template_id"] = template_id unless template_id.empty?
        vars = self.class.variables(variables)
        body["variables"] = vars unless vars.empty?
        decode(@transport.post_json(PATH, body, idempotency_key: key), normalized)
      end

      def inspect
        "#<#{self.class.name}>"
      end

      # @api private
      def self.normalize_phone(phone)
        message = "phone must contain 8-15 digits and may start with +"
        phone = text(phone, message)
        return phone if phone.match?(PHONE_WITH_PLUS)
        return "+#{phone}" if phone.match?(PHONE_DIGITS)

        raise ValidationError, message
      end

      # @api private
      # +value.to_s+ trimmed, or ValidationError(+message+) unless valid UTF-8.
      def self.text(value, message)
        text = Internal::Text.utf8(value.to_s)
        raise ValidationError, message if text.nil?

        text.strip
      end

      # @api private
      def self.variables(variables)
        return {} if variables.nil?
        raise ValidationError, "variables must be a Hash of strings" unless variables.is_a?(Hash)

        variables.to_h do |name, value|
          name = Internal::Text.utf8(name.is_a?(Symbol) ? name.to_s : name)
          value = Internal::Text.utf8(value)
          raise ValidationError, "variables must be a Hash of strings" unless name && value

          [name, value]
        end
      end

      private

      def decode(wire, normalized)
        raise InvalidResponseError, "invalid OTP response" unless wire.is_a?(Hash)

        fields = %w[request_id phone status template_used locale_used].to_h do |name|
          value = wire[name]
          raise InvalidResponseError, "invalid OTP response" unless value.nil? || value.is_a?(String)

          [name.to_sym, value.nil? || value.empty? ? nil : value]
        end
        fields[:request_id] ||= ""
        fields[:status] ||= ""
        fields[:phone] ||= normalized
        SendResponse.new(**fields).freeze
      end
    end
  end
end
