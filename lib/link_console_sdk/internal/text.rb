# frozen_string_literal: true

require "json"

module LinkConsole
  module Internal
    # UTF-8 checks for caller input and JSON decoding of response bodies, so
    # malformed bytes surface as SDK errors instead of ArgumentError,
    # Encoding::CompatibilityError or JSON::GeneratorError.
    module Text
      # Encodings whose bytes are read as UTF-8 as they are.
      UTF8_BYTES = [Encoding::UTF_8, Encoding::US_ASCII, Encoding::BINARY].freeze

      module_function

      # Returns +value+ as a valid UTF-8 String, or nil when it is not a
      # String, its bytes are not valid UTF-8, or it is in another encoding
      # (an ASCII-only String in an ASCII-compatible encoding is accepted).
      def utf8(value)
        return nil unless value.is_a?(String)

        encoding = value.encoding
        return value if encoding == Encoding::UTF_8 && value.valid_encoding?
        return nil unless UTF8_BYTES.include?(encoding) || (encoding.ascii_compatible? && value.ascii_only?)

        copy = value.dup.force_encoding(Encoding::UTF_8)
        copy.valid_encoding? ? copy : nil
      end

      # Parses a response body that must be valid UTF-8 JSON whose strings are
      # all valid UTF-8. Raises JSON::ParserError otherwise.
      def parse_json(body)
        text = utf8(body.to_s.b)
        raise JSON::ParserError, "response body is not valid UTF-8" if text.nil?

        value = JSON.parse(text)
        raise JSON::ParserError, "response body is not valid UTF-8" unless valid_strings?(value)

        value
      end

      # Parses an error body leniently: invalid UTF-8 bytes become U+FFFD.
      # Returns nil when the body is not JSON.
      def parse_json_lenient(body)
        text = body.to_s.b.force_encoding(Encoding::UTF_8).scrub
        value = JSON.parse(text)
        valid_strings?(value) ? value : nil
      rescue JSON::ParserError, EncodingError
        nil
      end

      # Keyword arguments for the keyword_init Struct +klass+ from a Hash with
      # String or Symbol keys; "method" means +payment_method+ and unknown keys
      # are ignored. Calls the block (which must raise) on any other key.
      def struct_fields(hash, klass)
        names = klass.members.to_h { |member| [member.to_s, member] }
        fields = {}
        hash.each_key do |key|
          name = key.is_a?(Symbol) ? key.to_s : utf8(key)
          yield if name.nil?
          fields[name] = hash[key]
        end
        fields["payment_method"] = fields.delete("method") if fields.key?("method")
        fields.each_with_object({}) { |(name, value), out| out[names[name]] = value if names.key?(name) }
      end

      def valid_strings?(value)
        case value
        when String then value.valid_encoding?
        when Array then value.all? { |item| valid_strings?(item) }
        when Hash then value.all? { |key, item| valid_strings?(key) && valid_strings?(item) }
        else true
        end
      end
    end
  end
end
