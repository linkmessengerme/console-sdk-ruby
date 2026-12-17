# frozen_string_literal: true

require_relative "test_helper"

class TransportTest < LinkTestCase
  OTP_PATH = "/sdk/v1/otp/send"

  def send_otp(client, **extra)
    client.otp.send_code(phone: "+85251234567", code: "123456", **extra)
  end

  def ok_otp
    json(200, { request_id: "req_1", phone: "+85251234567", status: "queued" })
  end

  def test_maps_api_error_envelope
    server, = product_server do
      json(401, { error: { code: "INVALID_TOKEN", message: "invalid or expired access token" } },
           "X-Request-Id" => "req-header")
    end
    error = assert_raises(LinkConsole::AuthenticationError) { send_otp(client_for(server)) }
    assert_equal "INVALID_TOKEN", error.code
    assert_equal 401, error.status_code
    assert_equal "invalid or expired access token", error.api_message
    assert_equal "req-header", error.request_id
    assert_equal "link: API error INVALID_TOKEN (401): invalid or expired access token", error.message
  end

  def test_error_classes_by_code
    cases = {
      "IDEMPOTENCY_KEY_CONFLICT" => LinkConsole::IdempotencyError,
      "TOO_MANY_REQUESTS" => LinkConsole::RateLimitError,
      "INSUFFICIENT_SCOPE" => LinkConsole::AuthenticationError,
      "SOMETHING_ELSE" => LinkConsole::APIError
    }
    cases.each do |code, klass|
      server, = product_server { json(409, { error: { code: code, message: "m" } }, "Retry-After" => "7") }
      error = assert_raises(LinkConsole::APIError) { send_otp(client_for(server)) }
      assert_instance_of klass, error
      assert_equal "7", error.retry_after if klass == LinkConsole::RateLimitError
    end
  end

  def test_non_json_error_uses_reason_phrase
    server, = product_server { [502, { "Content-Type" => "text/html" }, "<html>bad gateway</html>"] }
    error = assert_raises(LinkConsole::APIError) { send_otp(client_for(server)) }
    assert_equal "Bad Gateway", error.api_message
    assert_nil error.code
    assert_equal "<html>bad gateway</html>", error.body
  end

  def test_retries_request_in_progress_with_same_key_and_body
    calls = 0
    server, = product_server do
      calls += 1
      if calls == 1
        json(409, { error: { code: "IDEMPOTENCY_KEY_CONFLICT", message: "still in progress",
                             details: { reason: "request_in_progress" } } })
      else
        ok_otp
      end
    end
    response = send_otp(client_for(server, retry_config: fast_retries(1)), idempotency_key: "idem-1")
    assert_equal "queued", response.status
    sent = server.requests_to(OTP_PATH)
    assert_equal 2, sent.length
    assert_equal(["idem-1"], sent.map { |request| request.headers["idempotency-key"] }.uniq)
    assert_equal 1, sent.map(&:body).uniq.length
  end

  def test_does_not_retry_plain_conflict_or_validation
    calls = 0
    server, = product_server do
      calls += 1
      json(409, { error: { code: "IDEMPOTENCY_KEY_CONFLICT", message: "different body" } })
    end
    assert_raises(LinkConsole::IdempotencyError) { send_otp(client_for(server, retry_config: fast_retries)) }
    assert_equal 1, calls
  end

  def test_retries_transient_statuses_up_to_limit
    sleeps = []
    server, = product_server { json(503, { error: { code: "UNAVAILABLE", message: "try later" } }) }
    client = client_for(server, retry_config: LinkConsole::RetryConfig.new(max_retries: 2, initial_backoff: 0.1,
                                                                           max_backoff: 0.15),
                                sleeper: ->(seconds) { sleeps << seconds })
    assert_raises(LinkConsole::APIError) { send_otp(client) }
    assert_equal 3, server.requests_to(OTP_PATH).length
    assert_equal 2, sleeps.length
    assert(sleeps[0].between?(0.05, 0.1))
    assert(sleeps[1].between?(0.075, 0.15))
  end

  def test_bearer_minted_with_valid_assertion
    server, = product_server { ok_otp }
    fixed = Time.at(1_791_792_000)
    send_otp(client_for(server, clock: -> { fixed }))
    product = server.requests_to(OTP_PATH).first
    assert_equal "Bearer test-token", product.headers["authorization"]
    assert_equal "application/json", product.headers["content-type"]
    assert_equal "application/json", product.headers["accept"]
    assert_equal "link-console-sdk-ruby/#{LinkConsole::VERSION}", product.headers["user-agent"]

    token_request = server.requests_to("/oauth/v1/token").first
    assert_equal "application/x-www-form-urlencoded", token_request.headers["content-type"]
    assert_equal "application/json", token_request.headers["accept"]
    form = token_request.form
    assert_equal "client_credentials", form["grant_type"]
    assert_equal "urn:ietf:params:oauth:client-assertion-type:jwt-bearer", form["client_assertion_type"]
    assert_equal CLIENT_ID, form["client_id"]
    assert_equal "otp", form["scope"]

    header, claims, signature = form["client_assertion"].split(".")
    assert_equal '{"alg":"EdDSA","typ":"JWT"}', b64url_decode(header)
    public_key = OpenSSL::PKey.read(private_key.public_to_der)
    assert public_key.verify(nil, b64url_decode(signature), "#{header}.#{claims}")
    payload = JSON.parse(b64url_decode(claims))
    assert_equal [CLIENT_ID, CLIENT_ID, server.url], payload.values_at("iss", "sub", "aud")
    assert_equal [1_791_792_000, 1_791_792_300], payload.values_at("iat", "exp")
    assert_equal 16, b64url_decode(payload["jti"]).bytesize
  end

  def test_user_agent_suffix
    server, = product_server { ok_otp }
    send_otp(client_for(server, user_agent_suffix: "my-app/1.2"))
    assert_equal "link-console-sdk-ruby/#{LinkConsole::VERSION} my-app/1.2",
                 server.requests_to(OTP_PATH).first.headers["user-agent"]
  end

  def test_token_cached_until_expiry_skew
    now = Time.at(1_791_792_000)
    server, minted = product_server { ok_otp }
    client = client_for(server, clock: -> { now })
    send_otp(client)
    now += 869
    send_otp(client)
    assert_equal 1, minted["otp"]
    now += 2
    send_otp(client)
    assert_equal 2, minted["otp"]
  end

  def test_401_re_mints_once_and_resends
    calls = 0
    server, minted = product_server(per_scope: true) do |request|
      calls += 1
      if request.headers["authorization"] == "Bearer otp-1"
        json(401, { error: { code: "INVALID_TOKEN", message: "expired" } })
      else
        ok_otp
      end
    end
    response = send_otp(client_for(server))
    assert_equal "queued", response.status
    assert_equal 2, minted["otp"]
    assert_equal 2, calls
  end

  def test_401_twice_surfaces_authentication_error_without_loop
    server, minted = product_server(per_scope: true) do
      json(401, { error: { code: "INVALID_TOKEN", message: "revoked" } })
    end
    assert_raises(LinkConsole::AuthenticationError) { send_otp(client_for(server, retry_config: fast_retries)) }
    assert_equal 2, minted["otp"]
    assert_equal 2, server.requests_to(OTP_PATH).length
  end

  def test_token_endpoint_errors
    status = 400
    server = serve do |request|
      if request.path == "/oauth/v1/token"
        json(status, { error: "invalid_client", error_description: "unknown client" }, "X-Request-Id" => "tok-1")
      else
        ok_otp
      end
    end
    error = assert_raises(LinkConsole::AuthenticationError) { send_otp(client_for(server, retry_config: fast_retries)) }
    assert_equal ["INVALID_CLIENT", "unknown client", "tok-1"], [error.code, error.api_message, error.request_id]
    assert_equal 1, server.requests_to("/oauth/v1/token").length

    status = 503
    error = assert_raises(LinkConsole::APIError) { send_otp(client_for(server, retry_config: fast_retries)) }
    refute_kind_of LinkConsole::AuthenticationError, error
    assert_equal 4, server.requests_to("/oauth/v1/token").length
  end

  def test_token_endpoint_without_access_token
    server = serve { json(200, { token_type: "Bearer" }) }
    error = assert_raises(LinkConsole::AuthenticationError) { send_otp(client_for(server)) }
    assert_includes error.message, "token endpoint returned no access_token"
  end

  def test_connection_error_is_retried
    closed = TCPServer.new("127.0.0.1", 0)
    port = closed.addr[1]
    closed.close
    attempts = 0
    adapter = LinkConsole::HTTP::NetHTTPAdapter.new
    counting = lambda do |request|
      attempts += 1
      adapter.call(request)
    end
    client = LinkConsole::Client.new(client_id: CLIENT_ID, private_key: private_pem, base_url: "http://127.0.0.1:#{port}",
                                     http_adapter: counting, retry_config: fast_retries, sleeper: ->(_) {})
    error = assert_raises(LinkConsole::ConnectionError) { send_otp(client) }
    assert_includes error.message, "connection error"
    assert_equal 3, attempts
  end

  def test_timeout_is_connection_error
    server, = product_server do
      sleep 0.5
      ok_otp
    end
    assert_raises(LinkConsole::ConnectionError) { send_otp(client_for(server, timeout: 0.1)) }
  end

  def test_invalid_json_response
    server, = product_server { [200, TestSupport::JSON_TYPE, "{not json"] }
    assert_raises(LinkConsole::InvalidResponseError) { send_otp(client_for(server)) }
  end

  # Regression: an oversized 2xx body used to become {} and a successful OTP
  # response with empty request_id/status.
  def test_oversized_2xx_body_is_invalid_response
    big = %({"request_id":"req_1","status":"queued","pad":"#{'x' * (1 << 20)}"})
    [{ "Content-Type" => "application/json" }, # declared Content-Length over the cap
     { "Content-Type" => "application/json", "Content-Length" => nil }].each do |headers| # streamed until close
      server, = product_server { [200, headers, big] }
      assert_raises(LinkConsole::InvalidResponseError, headers.inspect) { send_otp(client_for(server)) }
    end
  end

  def test_oversized_body_from_custom_adapter
    responses = [
      [200, { "content-length" => ((1 << 20) + 1).to_s }, "".b], # declared only, body not read
      [200, {}, "{}#{' ' * (1 << 20)}".b] # body over the cap
    ]
    responses.each do |status, headers, body|
      adapter = lambda do |request|
        if request.url.end_with?("/oauth/v1/token")
          return LinkConsole::HTTP::Response.new(status: 200, headers: {},
                                                 body: '{"access_token":"t","expires_in":900}')
        end
        LinkConsole::HTTP::Response.new(status: status, headers: headers, body: body)
      end
      client = LinkConsole::Client.new(client_id: CLIENT_ID, private_key: private_pem, base_url: "http://127.0.0.1:9",
                                       http_adapter: adapter, retry_config: LinkConsole::RetryConfig.none)
      assert_raises(LinkConsole::InvalidResponseError) { send_otp(client) }
    end
  end

  def test_oversized_error_body_keeps_status
    server, = product_server do
      [503, { "Content-Type" => "application/json", "Content-Length" => nil }, "x" * ((1 << 20) + 10)]
    end
    error = assert_raises(LinkConsole::APIError) { send_otp(client_for(server)) }
    assert_equal [503, "Service Unavailable", 1 << 20], [error.status_code, error.api_message, error.body.bytesize]
  end

  def test_default_adapter_reads_at_most_limit_plus_one
    server = serve { [200, { "Content-Type" => "application/json" }, "y" * 5000] }
    request = LinkConsole::HTTP::Request.new(http_method: "GET", url: server.url, headers: {}, body: nil, timeout: 5,
                                             max_body_bytes: 100)
    response = LinkConsole::HTTP::NetHTTPAdapter.new.call(request)
    assert_equal ["5000", 101], [response.headers["content-length"], response.body.bytesize]
  end

  def test_per_scope_token_caches
    server, minted = product_server(per_scope: true) do |request|
      case request.path
      when OTP_PATH then ok_otp
      else json(200, { receipt: { id: "r1" } })
      end
    end
    client = client_for(server)
    2.times { send_otp(client) }
    2.times { client.receipts.get("r1") }
    assert_equal({ "otp" => 1, "receipts" => 1 }, minted)
    assert_equal "Bearer receipts-1", server.requests_to("/sdk/v1/receipts/get").last.headers["authorization"]
    assert_equal "Bearer otp-1", server.requests_to(OTP_PATH).last.headers["authorization"]
  end
end
