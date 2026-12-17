# frozen_string_literal: true

require "json"
require "uri"

module LinkConsole
  module Internal
    # Authenticated JSON transport for product calls (/sdk/v1/...): app token
    # per scope, single re-mint on 401, typed errors and bounded retries.
    class Transport
      MAX_BODY = 1 << 20

      def initialize(http:, base_url:, token_source:, user_agent:, retry_config:, timeout:, sleeper:)
        @http = http
        @base_uri = URI.parse(base_url.to_s.strip.sub(%r{/+\z}, ""))
        @tokens = token_source
        @user_agent = user_agent
        @retry = retry_config
        @timeout = timeout
        @sleeper = sleeper
      end

      # POSTs +body+ as JSON and returns the decoded JSON response ({} for an
      # empty body). Retries only when an idempotency key is set or the call is
      # marked +retry_safe+; the same key and identical body are reused.
      def post_json(path, body, idempotency_key: nil, retry_safe: false)
        payload = encode(body)
        attempts = 1
        attempts += @retry.max_retries if (idempotency_key || retry_safe) && @retry.max_retries.positive?
        attempt = 0
        begin
          @sleeper.call(backoff(attempt)) if attempt.positive?
          once(url_for(path), payload, idempotency_key)
        rescue APIError, ConnectionError => e
          attempt += 1
          retry if attempt < attempts && ErrorDecoder.retryable?(e)
          raise
        end
      end

      def inspect
        "#<#{self.class.name} scope=#{@tokens.scope.inspect}>"
      end

      private

      # Request strings must be valid UTF-8 (callers check most fields first).
      def encode(body)
        JSON.generate(body)
      rescue JSON::GeneratorError, EncodingError
        raise ValidationError, "request contains a value that is not valid UTF-8 JSON", cause: nil
      end

      def url_for(path)
        uri = @base_uri.dup
        uri.path = "#{@base_uri.path.sub(%r{/+\z}, '')}/#{path.sub(%r{\A/+}, '')}"
        uri.to_s
      end

      def once(url, payload, idempotency_key)
        token = @tokens.token
        response = send_request(url, payload, token, idempotency_key)
        # The token may have expired or been revoked since it was minted:
        # re-mint once and resend if the new token differs.
        if response.status == 401
          @tokens.invalidate
          fresh = begin
            @tokens.token
          rescue Error
            nil
          end
          response = send_request(url, payload, fresh, idempotency_key) if fresh && fresh != token
        end
        decode(response)
      end

      def send_request(url, payload, token, idempotency_key)
        headers = { "Content-Type" => "application/json", "Accept" => "application/json",
                    "User-Agent" => @user_agent, "Authorization" => "Bearer #{token}" }
        headers["Idempotency-Key"] = idempotency_key if idempotency_key
        request = HTTP::Request.new(http_method: "POST", url: url, headers: headers, body: payload,
                                    timeout: @timeout, max_body_bytes: MAX_BODY)
        begin
          response = @http.call(request)
        rescue StandardError => e
          failure = e
        end
        raise ConnectionError, "link: connection error: #{failure.class}: #{failure.message}", cause: nil if failure

        response
      end

      # Like Go, at most MAX_BODY bytes are used. A 2xx body over the limit
      # (read past it, or declared by Content-Length) is necessarily
      # incomplete, so it is an InvalidResponseError rather than {}.
      def decode(response)
        body = response.body.to_s
        oversized = body.bytesize > MAX_BODY || declared_oversized?(response.headers)
        body = body.byteslice(0, MAX_BODY)
        raise ErrorDecoder.decode(response.status, response.headers, body) unless (200..299).cover?(response.status)
        raise InvalidResponseError, "response body exceeds #{MAX_BODY} bytes", cause: nil if oversized
        return {} if body.empty?

        Text.parse_json(body)
      rescue JSON::ParserError, EncodingError
        raise InvalidResponseError, "decode response body failed", cause: nil
      end

      def declared_oversized?(headers)
        declared = headers["content-length"]
        declared.is_a?(String) && declared.b.match?(/\A\d+\z/) && declared.to_i > MAX_BODY
      end

      def backoff(attempt)
        initial = @retry.initial_backoff
        max = @retry.max_backoff
        delay = [initial * (2**(attempt - 1)), max].min
        (delay / 2.0) + (rand * (delay / 2.0))
      end
    end
  end
end
