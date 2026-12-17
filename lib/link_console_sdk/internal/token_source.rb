# frozen_string_literal: true

require "json"
require "securerandom"
require "uri"

module LinkConsole
  module Internal
    # Mints a private_key_jwt client assertion and exchanges it for a
    # short-lived app access token (client_credentials grant), caching the token
    # until shortly before it expires. One token source per scope; thread-safe
    # (one mint at a time).
    class TokenSource
      GRANT_TYPE = "client_credentials"
      ASSERTION_TYPE = "urn:ietf:params:oauth:client-assertion-type:jwt-bearer"
      ASSERTION_TTL = 300
      EXPIRY_SKEW = 30
      JWT_HEADER = '{"alg":"EdDSA","typ":"JWT"}'
      MAX_BODY = 1 << 20

      attr_reader :scope

      def initialize(http:, token_url:, client_id:, issuer:, private_key:, scope:, user_agent:, timeout:, clock:)
        @http = http
        @token_url = token_url
        @client_id = client_id
        @issuer = issuer
        @private_key = private_key
        @scope = scope
        @user_agent = user_agent
        @timeout = timeout
        @clock = clock
        @mutex = Mutex.new
        @token = nil
        @expiry = nil
      end

      # Returns a cached or freshly minted access token.
      def token
        @mutex.synchronize do
          now = @clock.call
          return @token if @token && now < @expiry

          refresh(now)
        end
      end

      # Clears the cache (called on a 401 so the next request mints again).
      def invalidate
        @mutex.synchronize do
          @token = nil
          @expiry = nil
        end
      end

      def inspect
        "#<#{self.class.name} scope=#{@scope.inspect}>"
      end

      private

      def refresh(now)
        response = post_form(form(now))
        success = (200..299).cover?(response.status)
        parsed = parse(response.body, strict: success)
        error!(response, parsed) unless success
        access_token = parsed["access_token"]
        unless access_token.is_a?(String) && !access_token.empty?
          raise AuthenticationError.new(status_code: response.status,
                                        message: "token endpoint returned no access_token")
        end

        ttl = parsed["expires_in"].is_a?(Integer) ? parsed["expires_in"] : 0
        @expiry = now + (ttl <= EXPIRY_SKEW ? ttl : ttl - EXPIRY_SKEW)
        @token = access_token
      end

      def form(now)
        fields = {
          "grant_type" => GRANT_TYPE,
          "client_assertion_type" => ASSERTION_TYPE,
          "client_assertion" => assertion(now),
          "client_id" => @client_id
        }
        fields["scope"] = @scope if @scope && !@scope.empty?
        URI.encode_www_form(fields)
      end

      def post_form(body)
        request = HTTP::Request.new(
          http_method: "POST", url: @token_url, body: body, timeout: @timeout, max_body_bytes: MAX_BODY,
          headers: { "Content-Type" => "application/x-www-form-urlencoded", "Accept" => "application/json",
                     "User-Agent" => @user_agent }
        )
        begin
          response = @http.call(request)
        rescue StandardError => e
          failure = e
        end
        raise ConnectionError, "link: connection error: #{failure.class}: #{failure.message}", cause: nil if failure

        response.body = response.body.to_s.byteslice(0, MAX_BODY)
        response
      end

      # A 2xx body must be valid UTF-8 JSON (otherwise there is no usable
      # access_token); an error body is read leniently for its messages.
      def parse(body, strict:)
        value = if body.empty? then nil
                elsif strict then Text.parse_json(body)
                else Text.parse_json_lenient(body)
                end
        value.is_a?(Hash) ? value : {}
      rescue JSON::ParserError, EncodingError
        {}
      end

      # 5xx, 408 and 429 are retryable APIErrors; other statuses are
      # AuthenticationErrors (invalid_client and similar are not retryable).
      def error!(response, parsed)
        error = parsed["error"].is_a?(String) ? parsed["error"] : ""
        description = parsed["error_description"].is_a?(String) ? parsed["error_description"] : ""
        message = [description, error, ErrorDecoder.status_text(response.status)].find { |text| !text.empty? } || ""
        init = { status_code: response.status, code: error.empty? ? nil : error.upcase, message: message,
                 request_id: response.headers["x-request-id"] }
        status = response.status
        raise APIError.new(**init) if status >= 500 || status == 408 || status == 429

        raise AuthenticationError.new(**init)
      end

      def assertion(now)
        issued = now.to_i
        claims = {
          "iss" => @client_id, "sub" => @client_id, "aud" => @issuer,
          "iat" => issued, "exp" => issued + ASSERTION_TTL, "jti" => Codec.b64url(SecureRandom.random_bytes(16))
        }
        signing_input = "#{Codec.b64url(JWT_HEADER)}.#{Codec.b64url(JSON.generate(claims))}"
        "#{signing_input}.#{Codec.b64url(@private_key.sign(nil, signing_input))}"
      end
    end
  end
end
