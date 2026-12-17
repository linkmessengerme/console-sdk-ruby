# frozen_string_literal: true

require_relative "test_helper"

class UserInfoTest < LinkTestCase
  MINI_TOKEN = "ma_#{'x' * 43}".freeze
  PHONE = "+85251234567"

  def user_server(&)
    serve(&)
  end

  def test_products_and_fresh_fields
    calls = 0
    server = user_server do |_request|
      calls += 1
      case calls
      when 1
        json(200, { sub: "u1", name: "Test User", preferred_username: "alex", picture: "https://img.example.test/a",
                    phone_number: PHONE, phone_number_verified: false })
      when 2
        profile = { name: "Test User", username: "user", avatar_url: "https://img.example.test/a" }
        json(200, { sub: "u1", profile: profile, phone_number: PHONE })
      else
        json(200, { sub: "u1", phone_number_verified: true }, "Set-Cookie" => "session=unrelated")
      end
    end
    client = client_for(server)

    login = client.login.get_user_info("user-token", expected_subject: "u1")
    assert_equal ["u1", "Test User", "alex", "https://img.example.test/a", PHONE, false],
                 [login.sub, login.name, login.preferred_username, login.picture, login.phone_number,
                  login.phone_number_verified]

    mini = client.mini_apps.get_user_info(MINI_TOKEN, expected_subject: "u1")
    assert_equal "https://img.example.test/a", mini.profile.avatar_url
    assert_equal PHONE, mini.phone_number
    assert_nil mini.phone_number_verified

    fresh = client.login.get_user_info("user-token")
    assert_nil fresh.phone_number
    assert_nil fresh.phone_number_verified
    assert_nil fresh.name
    assert_equal 3, calls

    login_request, mini_request, fresh_request = server.requests
    assert_equal ["GET", "/oauth/v1/userinfo", "Bearer user-token"],
                 [login_request.http_method, login_request.path, login_request.headers["authorization"]]
    assert_equal ["GET", "/miniapps/v1/userinfo", "Bearer #{MINI_TOKEN}"],
                 [mini_request.http_method, mini_request.path, mini_request.headers["authorization"]]
    server.requests.each do |request|
      assert_nil request.query
      assert_empty request.body
      assert_nil request.headers["cookie"]
      assert_equal "no-store", request.headers["cache-control"]
      assert_equal "application/json", request.headers["accept"]
    end
    assert_nil fresh_request.headers["cookie"]
  end

  def test_concurrent_users_do_not_change_otp_token
    server, minted = product_server do |request|
      if request.path == "/sdk/v1/otp/send"
        json(200, { request_id: "r1", phone: PHONE, status: "queued" })
      else
        json(200, { sub: request.headers["authorization"].delete_prefix("Bearer ") })
      end
    end
    client = client_for(server)
    client.otp.send_code(phone: PHONE, code: "123456")
    %w[alice bob carol dave].map do |sub|
      Thread.new { assert_equal sub, client.login.get_user_info(sub, expected_subject: sub).sub }
    end.each(&:join)
    client.otp.send_code(phone: PHONE, code: "123456")
    assert_equal 1, minted["otp"]
    assert(server.requests_to("/sdk/v1/otp/send").all? { |r| r.headers["authorization"] == "Bearer test-token" })
  end

  def test_http_failure_is_sanitized_and_never_retried
    expected = { 401 => LinkConsole::AuthenticationError, 403 => LinkConsole::AuthenticationError,
                 429 => LinkConsole::RateLimitError, 503 => LinkConsole::APIError, 302 => LinkConsole::APIError }
    expected.each do |status, klass|
      server = user_server do
        [status, { "Content-Type" => "application/json", "Location" => "https://elsewhere.example.test" },
         "secret-token #{PHONE}"]
      end
      error = assert_raises(LinkConsole::APIError) do
        client_for(server, retry_config: fast_retries).login.get_user_info("secret-token")
      end
      assert_instance_of klass, error
      assert_equal status, error.status_code
      assert_equal 1, server.requests.length
      refute_includes error.message, "secret-token"
      refute_includes error.message, PHONE
      assert_nil error.body
    end
  end

  def test_rejects_bad_responses
    bodies = [
      "{}", "null", "[]", '{"sub":123}', '{"sub":"other"}', '{"sub":"u1","name":{}}',
      '{"sub":"u1","phone_number":123}', '{"sub":"u1","phone_number":"85251234567"}',
      '{"sub":"u1","phone_number_verified":"true"}', "not-json", "\xFF".b,
      %({"sub":"u1","extra":"#{'x' * (64 * 1024)}"})
    ]
    bodies.each do |body|
      server = user_server { [200, TestSupport::JSON_TYPE, body] }
      assert_raises(LinkConsole::InvalidResponseError, "accepted length #{body.bytesize}") do
        client_for(server).login.get_user_info("token", expected_subject: "u1")
      end
    end
    ['{"sub":"u1","profile":[]}', '{"sub":"u1","profile":{"avatar_url":123}}'].each do |body|
      server = user_server { [200, TestSupport::JSON_TYPE, body] }
      assert_raises(LinkConsole::InvalidResponseError) { client_for(server).mini_apps.get_user_info(MINI_TOKEN) }
    end
  end

  def test_rejects_wrong_content_type_and_declared_length
    server = user_server { [200, { "Content-Type" => "text/html" }, '{"sub":"u1"}'] }
    assert_raises(LinkConsole::InvalidResponseError) { client_for(server).login.get_user_info("token") }
    server = user_server do
      [200, { "Content-Type" => "application/json", "Content-Length" => "65537" }, '{"sub":"u1"}']
    end
    assert_raises(LinkConsole::InvalidResponseError) { client_for(server).login.get_user_info("token") }
    server = user_server { [200, { "Content-Type" => "application/json; charset=utf-8" }, '{"sub":"u1"}'] }
    assert_equal "u1", client_for(server).login.get_user_info("token").sub
  end

  def test_input_validation_before_io
    server = user_server { [500, {}, "unexpected request"] }
    client = client_for(server)
    ["", "Bearer token", "token\r\nHeader: value", "x" * 8193, nil].each do |token|
      assert_raises(LinkConsole::ValidationError) { client.login.get_user_info(token) }
    end
    ["oauth-token", "ma_#{'x' * 42}", "ma_#{'x' * 42}!"].each do |token|
      assert_raises(LinkConsole::ValidationError) { client.mini_apps.get_user_info(token) }
    end
    assert_raises(LinkConsole::ValidationError) { client.login.get_user_info("token", expected_subject: "") }
    assert_raises(LinkConsole::ValidationError) { client.login.get_user_info("token", expected_subject: "s" * 256) }
    ["http://api.example.test", "https://user:password@api.example.test", "#{server.url}/prefix",
     "#{server.url}?key=secret"].each do |base|
      unsafe = LinkConsole::Client.new(client_id: CLIENT_ID, private_key: private_pem, base_url: base)
      error = assert_raises(LinkConsole::ConfigError, base) { unsafe.login.get_user_info("token") }
      assert_includes error.message, "trusted HTTPS API origin"
    end
    assert_empty server.requests
  end

  def test_network_failure_is_sanitized
    leaking = ->(_request) { raise IOError, "secret-token #{PHONE}" }
    client = LinkConsole::Client.new(client_id: CLIENT_ID, private_key: private_pem, base_url: "https://api.example.test",
                                     http_adapter: leaking)
    error = assert_raises(LinkConsole::ConnectionError) { client.login.get_user_info("secret-token") }
    refute_includes error.message, "secret-token"
    refute_includes error.message, PHONE
    assert_nil error.cause
  end

  def test_timeout_is_connection_error
    server = user_server do
      sleep 0.5
      json(200, { sub: "u1" })
    end
    error = assert_raises(LinkConsole::ConnectionError) { client_for(server, timeout: 0.1).login.get_user_info("token") }
    assert_equal "UserInfo request timed out", error.message
  end
end
