# frozen_string_literal: true

require "json"

module LinkConsole
  # Error taxonomy.
  #
  # - {ConfigError} / {ValidationError}: raised locally, before any request
  #   leaves the process (bad credentials, options, phone, code, tokens).
  # - {APIError} and its subclasses: the gateway returned a non-2xx response.
  #   {AuthenticationError}, {IdempotencyError} and {RateLimitError} are keyed
  #   off the error code; {ReceiptResultError} is a receipts domain refusal.
  # - {ConnectionError}: the request never produced an HTTP response
  #   (network failure, timeout).
  # - {InvalidResponseError}: a response that does not match the contract.
  #
  # Every error extends {Error}, so <tt>rescue LinkConsole::Error</tt> captures
  # everything this SDK raises. Messages never contain tokens, private keys,
  # phone numbers or raw user data.
  class Error < StandardError; end

  # Invalid credentials or client configuration.
  class ConfigError < Error; end

  # Invalid request input, including user tokens (raised before I/O).
  class ValidationError < Error; end

  # Invalid API response, including UserInfo schema/subject and payment data.
  class InvalidResponseError < Error; end

  # The request failed before an HTTP response (network error, timeout).
  class ConnectionError < Error; end

  # The gateway returned a non-2xx HTTP status.
  class APIError < Error
    # @return [Integer] HTTP status code
    attr_reader :status_code
    # @return [String, nil] gateway error code, e.g. "INVALID_TOKEN" or "ERROR_CODE_NOT_FOUND"
    attr_reader :code
    # @return [String] the gateway's error message (defaults to the HTTP reason phrase)
    attr_reader :api_message
    # @return [Hash{String => Object}] error details (never nil)
    attr_reader :details
    # @return [String, nil] X-Request-Id response header, or the ProtoJSON error's request_id
    attr_reader :request_id
    # @return [String, nil] raw response body (at most 1 MiB)
    attr_reader :body

    def initialize(status_code:, message:, code: nil, details: nil, request_id: nil, body: nil)
      @status_code = status_code
      @code = code
      @api_message = message.to_s
      @details = details || {}
      @request_id = request_id
      @body = body
      super(format_message)
    end

    private

    def format_message
      return "link: API error (#{status_code}): #{api_message}" if code.nil? || code.empty?

      "link: API error #{code} (#{status_code}): #{api_message}"
    end
  end

  # Bearer rejected or access denied, including ProtoJSON authentication errors.
  class AuthenticationError < APIError; end

  # Idempotency key reused with a different payload (IDEMPOTENCY_KEY_CONFLICT).
  class IdempotencyError < APIError; end

  # Rate limit exceeded (TOO_MANY_REQUESTS or ERROR_CODE_RATE_LIMITED).
  class RateLimitError < APIError
    # @return [String, nil] raw Retry-After header value
    attr_reader :retry_after

    def initialize(retry_after: nil, **kwargs)
      @retry_after = retry_after
      super(**kwargs)
    end
  end

  # A Login ID token failed validation.
  class InvalidIdTokenError < Error
    def initialize(msg = "ID token validation failed")
      super
    end
  end

  # Login discovery or signing keys are unavailable or untrusted.
  class LoginKeySourceError < Error
    def initialize(msg = "Login signing keys unavailable")
      super
    end
  end

  # Invalid trusted Login configuration.
  class InvalidLoginConfigError < ConfigError
    def initialize(msg = "invalid Login configuration")
      super
    end
  end

  # Gateway error codes.
  module ErrorCodes
    INVALID_TOKEN = "INVALID_TOKEN"
    INSUFFICIENT_SCOPE = "INSUFFICIENT_SCOPE"
    IDEMPOTENCY_KEY_CONFLICT = "IDEMPOTENCY_KEY_CONFLICT"
    TOO_MANY_REQUESTS = "TOO_MANY_REQUESTS"
    AUTHENTICATION = [INVALID_TOKEN, INSUFFICIENT_SCOPE, "ERROR_CODE_UNAUTHENTICATED",
                      "ERROR_CODE_PERMISSION_DENIED"].freeze
    RATE_LIMITED = [TOO_MANY_REQUESTS, "ERROR_CODE_RATE_LIMITED"].freeze
  end

  # Standard HTTP reason phrases (used as the default error message).
  STATUS_TEXT = {
    300 => "Multiple Choices", 301 => "Moved Permanently", 302 => "Found", 303 => "See Other",
    304 => "Not Modified", 307 => "Temporary Redirect", 308 => "Permanent Redirect",
    400 => "Bad Request", 401 => "Unauthorized", 402 => "Payment Required", 403 => "Forbidden",
    404 => "Not Found", 405 => "Method Not Allowed", 406 => "Not Acceptable",
    407 => "Proxy Authentication Required", 408 => "Request Timeout", 409 => "Conflict",
    410 => "Gone", 411 => "Length Required", 412 => "Precondition Failed",
    413 => "Request Entity Too Large", 414 => "Request URI Too Long",
    415 => "Unsupported Media Type", 416 => "Requested Range Not Satisfiable",
    417 => "Expectation Failed", 418 => "I'm a teapot", 421 => "Misdirected Request",
    422 => "Unprocessable Entity", 423 => "Locked", 424 => "Failed Dependency", 425 => "Too Early",
    426 => "Upgrade Required", 428 => "Precondition Required", 429 => "Too Many Requests",
    431 => "Request Header Fields Too Large", 451 => "Unavailable For Legal Reasons",
    500 => "Internal Server Error", 501 => "Not Implemented", 502 => "Bad Gateway",
    503 => "Service Unavailable", 504 => "Gateway Timeout", 505 => "HTTP Version Not Supported",
    507 => "Insufficient Storage", 508 => "Loop Detected", 511 => "Network Authentication Required"
  }.freeze

  # @api private
  module ErrorDecoder
    module_function

    def status_text(status)
      STATUS_TEXT.fetch(status, "")
    end

    # Maps a non-2xx gateway response to the matching typed {APIError}.
    def decode(status, headers, body)
      init = { status_code: status, message: status_text(status), request_id: headers["x-request-id"],
               body: body.nil? || body.empty? ? nil : body }
      parsed = parse(body)
      fields = envelope_fields(parsed) || proto_fields(parsed, init[:request_id])
      init.merge!(fields) if fields
      build(init, headers)
    end

    # Parses an error body; invalid UTF-8 bytes become U+FFFD (as in Go).
    def parse(body)
      return nil if body.nil? || body.empty?

      value = Internal::Text.parse_json_lenient(body)
      value.is_a?(Hash) ? value : nil
    end

    # OTP envelope: {"error":{"code","message","details"}}.
    def envelope_fields(parsed)
      err = parsed && parsed["error"]
      return nil unless err.is_a?(Hash) && err["code"].is_a?(String) && !err["code"].empty?

      fields = { code: err["code"], message: err["message"].is_a?(String) ? err["message"] : "" }
      fields[:details] = err["details"] if err["details"].is_a?(Hash)
      fields
    end

    # ProtoJSON common.v1.ApiError used by payments and receipts.
    def proto_fields(parsed, header_request_id)
      return nil unless parsed && parsed["code"].is_a?(String) && !parsed["code"].empty?

      fields = { code: parsed["code"], details: proto_details(parsed) }
      fields[:message] = parsed["detail"] if parsed["detail"].is_a?(String) && !parsed["detail"].empty?
      if (header_request_id.nil? || header_request_id.empty?) && parsed["request_id"].is_a?(String)
        fields[:request_id] = parsed["request_id"]
      end
      fields
    end

    def proto_details(parsed)
      details = {}
      details["trace_id"] = parsed["trace_id"] if parsed["trace_id"].is_a?(String) && !parsed["trace_id"].empty?
      details["field_violations"] = parsed["field_violations"] if parsed["field_violations"].is_a?(Array)
      details["rate_limit"] = parsed["rate_limit"] if parsed["rate_limit"].is_a?(Hash)
      details
    end

    def build(init, headers)
      code = init[:code]
      return AuthenticationError.new(**init) if ErrorCodes::AUTHENTICATION.include?(code)
      return IdempotencyError.new(**init) if code == ErrorCodes::IDEMPOTENCY_KEY_CONFLICT
      return RateLimitError.new(retry_after: headers["retry-after"], **init) if ErrorCodes::RATE_LIMITED.include?(code)

      APIError.new(**init)
    end

    # Whether a failed attempt may be retried (idempotent or retry-safe calls only).
    def retryable?(error)
      return true if error.is_a?(ConnectionError)
      return false if !error.is_a?(APIError) || domain_result?(error)

      case error.status_code
      when 408, 429, 500, 502, 503, 504 then true
      when 409
        error.code == ErrorCodes::IDEMPOTENCY_KEY_CONFLICT && error.details["reason"] == "request_in_progress"
      else false
      end
    end

    # A business refusal: a body with a non-empty "result" code (for example a
    # receipt recipient limit) and no error code. The same request gets the
    # same answer, so it is final and never retried, whatever the status.
    def domain_result?(error)
      return false unless error.code.nil? || error.code.empty?

      result = parse(error.body)&.fetch("result", nil)
      result.is_a?(String) && !result.empty?
    end
  end
end
