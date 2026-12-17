# frozen_string_literal: true

module LinkConsole
  # @api private
  module Internal
    # Base64url, int64 and RFC 3339 helpers shared by the services.
    module Codec
      INT64_MIN = -(2**63)
      INT64_MAX = (2**63) - 1
      INT64_STRING = /\A[+-]?[0-9]{1,20}\z/
      RFC3339 = /\A(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,9}))?(Z|[+-]\d{2}:\d{2})\z/

      module_function

      # Unpadded base64url encoding.
      def b64url(bytes)
        [bytes].pack("m0").tr("+/", "-_").delete("=")
      end

      # Decodes unpadded base64url; returns nil when the input is not canonical.
      def b64url_decode(text)
        return nil unless text.is_a?(String) && text.match?(/\A[A-Za-z0-9_-]*\z/) && text.length % 4 != 1

        padded = text.tr("-_", "+/")
        padded += "=" * ((4 - (padded.length % 4)) % 4)
        bytes = padded.unpack1("m0")
        b64url(bytes) == text ? bytes : nil
      rescue ArgumentError
        nil
      end

      def int64?(value)
        value.is_a?(Integer) && value.between?(INT64_MIN, INT64_MAX)
      end

      # Parses a ProtoJSON int64 (decimal string, also tolerating a JSON integer).
      # Returns nil on failure; a missing value is 0.
      def parse_int64(value)
        return 0 if value.nil?

        number = case value
                 when Integer then value
                 when String then value.match?(INT64_STRING) ? Integer(value, 10) : nil
                 end
        number if number && int64?(number)
      end

      # Parses an RFC 3339 timestamp, keeping nanoseconds. Returns nil on failure.
      def parse_time(value)
        match = value.is_a?(String) ? RFC3339.match(value) : nil
        return nil unless match

        year, month, day, hour, minute, second = match.captures.first(6).map { |part| Integer(part, 10) }
        fraction = match[7] ? Rational(Integer(match[7], 10), 10**match[7].length) : 0
        zone = match[8] == "Z" ? "+00:00" : match[8]
        time = Time.new(year, month, day, hour, minute, second + fraction, zone)
        return nil unless [time.year, time.month, time.day, time.hour, time.min, time.sec] ==
                          [year, month, day, hour, minute, second]

        time.utc
      rescue ArgumentError
        nil
      end

      # Formats a Time as RFC 3339 in UTC with up to nine fractional digits.
      def format_time(time)
        utc = time.getutc
        text = utc.strftime("%Y-%m-%dT%H:%M:%S")
        text += ".#{format('%09d', utc.nsec).sub(/0+\z/, '')}" if utc.nsec.positive?
        "#{text}Z"
      end
    end
  end
end
