# frozen_string_literal: true

require "json"
require "uri"

module LinkConsole
  module Internal
    # GETs UserInfo with the supplied user bearer only: no app token, no
    # retries, no redirects, no cookies, no caching. Errors never carry the
    # response body, the token or the raw network failure text.
    class UserTransport
      MAX_BODY = 64 * 1024
      BEARER = %r{\A[A-Za-z0-9._~+/-]+=*\z}
      LOOPBACK = %w[localhost 127.0.0.1 ::1].freeze
      INVALID_ORIGIN = "UserInfo requires a trusted HTTPS API origin (HTTP only on loopback)"
      FAILED = "UserInfo request failed"

      def initialize(http:, base_url:, user_agent:, timeout:)
        @http = http
        @base_url = base_url.to_s
        @user_agent = user_agent
        @timeout = timeout
      end

      def self.valid_token?(token)
        token = Text.utf8(token)
        !token.nil? && !token.empty? && token.bytesize <= 8192 && token.match?(BEARER)
      end

      def self.trusted_origin?(uri)
        return false unless uri.is_a?(URI::HTTP) && uri.host && !uri.host.empty?

        loopback = LOOPBACK.include?(uri.hostname)
        (uri.scheme == "https" || (uri.scheme == "http" && loopback)) && uri.userinfo.nil? &&
          uri.query.nil? && uri.fragment.nil? && ["", "/"].include?(uri.path)
      end

      # Returns the decoded JSON body of a 200 response.
      def get_json(path, token)
        raise ValidationError, "a valid user access token is required" unless self.class.valid_token?(token)

        url = target(path)
        response = perform(url, token)
        check_status!(response.status)
        decode(response)
      end

      def inspect
        "#<#{self.class.name}>"
      end

      private

      def target(path)
        uri = begin
          URI.parse(@base_url)
        rescue URI::InvalidURIError
          nil
        end
        raise ConfigError, INVALID_ORIGIN unless self.class.trusted_origin?(uri)

        uri = uri.dup
        uri.path = path
        uri.to_s
      end

      def perform(url, token)
        request = HTTP::Request.new(
          http_method: "GET", url: url, body: nil, timeout: @timeout, max_body_bytes: MAX_BODY,
          headers: { "Authorization" => "Bearer #{token}", "Accept" => "application/json",
                     "Cache-Control" => "no-store", "User-Agent" => @user_agent }
        )
        begin
          return @http.call(request)
        rescue StandardError => e
          timed_out = e.is_a?(Timeout::Error)
        end
        # The raw cause may echo the request or headers: do not attach it.
        raise ConnectionError, timed_out ? "UserInfo request timed out" : FAILED, cause: nil
      end

      def check_status!(status)
        return if status == 200

        case status
        when 401 then raise AuthenticationError.new(status_code: status, code: ErrorCodes::INVALID_TOKEN,
                                                    message: FAILED)
        when 403
          raise AuthenticationError.new(status_code: status, code: ErrorCodes::INSUFFICIENT_SCOPE, message: FAILED)
        when 429 then raise RateLimitError.new(status_code: status, code: ErrorCodes::TOO_MANY_REQUESTS,
                                               message: FAILED)
        else raise APIError.new(status_code: status, message: FAILED)
        end
      end

      def decode(response)
        media = response.headers["content-type"].to_s.b.split(";").first.to_s.strip.downcase
        declared = response.headers["content-length"]
        body = response.body.to_s
        invalid! unless media == "application/json"
        invalid! if declared.is_a?(String) && declared.b.match?(/\A\d+\z/) && declared.to_i > MAX_BODY
        invalid! if body.bytesize > MAX_BODY

        Text.parse_json(body)
      rescue JSON::ParserError, EncodingError
        invalid!
      end

      def invalid!
        raise InvalidResponseError, "invalid API response", cause: nil
      end
    end
  end
end
