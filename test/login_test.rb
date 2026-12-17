# frozen_string_literal: true

require_relative "test_helper"

class LoginTest < LinkTestCase
  ISSUER = "https://issuer.example.test"
  NONCE = "n" * 43
  NOW = 1_791_792_000

  # Mutable discovery/JWKS/profile served from a local fake origin.
  class Fixture
    attr_accessor :discovery, :jwks, :profile, :status, :now, :signing_key
    attr_reader :server, :client

    def initialize(test)
      @test = test
      @signing_key = OpenSSL::PKey.generate_key("ED25519")
      @status = 200
      @now = Time.at(NOW)
      @server = test.serve { |request| answer(request) }
      @discovery = { "issuer" => ISSUER, "jwks_uri" => "#{base}/oauth/v1/jwks.json",
                     "id_token_signing_alg_values_supported" => ["EdDSA"] }
      @jwks = { "keys" => [jwk("key1", @signing_key)] }
      @profile = { "sub" => "user1", "name" => "Test", "phone_number" => "+85251234567" }
      @client = LinkConsole::LoginClient.new(issuer: ISSUER, api_base_url: base,
                                             client_ids: %w[ios-client android-client], clock: -> { @now })
    end

    def base
      @server.url
    end

    def calls
      @server.requests.length
    end

    def jwk(kid, key)
      { "kid" => kid, "kty" => "OKP", "crv" => "Ed25519", "alg" => "EdDSA", "use" => "sig",
        "x" => TestSupport.b64url(TestSupport.raw_public_key(key)) }
    end

    def token(key: @signing_key)
      claims = { "iss" => ISSUER, "sub" => "user1", "aud" => ["ios-client"], "azp" => "ios-client", "nonce" => NONCE,
                 "iat" => @now.to_i, "exp" => @now.to_i + 300 }
      header = { "alg" => "EdDSA", "typ" => "JWT", "kid" => "key1" }
      yield claims, header if block_given?
      input = "#{TestSupport.b64url(JSON.generate(header))}.#{TestSupport.b64url(JSON.generate(claims))}"
      "#{input}.#{TestSupport.b64url(key.sign(nil, input))}"
    end

    private

    def answer(request)
      body = case request.path
             when "/.well-known/openid-configuration" then @discovery
             when "/oauth/v1/jwks.json" then @jwks
             when "/oauth/v1/userinfo" then @profile
             else return [404, {}, ""]
             end
      [@status, TestSupport::JSON_TYPE, JSON.generate(body)]
    end
  end

  def fixture
    Fixture.new(self)
  end

  def test_verify_and_subject_bound_user_info
    f = fixture
    raw = f.token
    20.times.map do
      Thread.new do
        claims = f.client.verify_id_token(raw, NONCE)
        assert_equal ["user1", "ios-client", ISSUER, NONCE],
                     [claims.subject, claims.client_id, claims.issuer, claims.nonce]
        assert_equal Time.at(NOW + 300), claims.expires_at
        assert_equal "", claims.device_trust
      end
    end.each(&:join)
    assert_equal 2, f.calls
    f.server.requests.each do |request|
      assert_nil request.headers["authorization"]
      assert_nil request.headers["cookie"]
    end

    profile = f.client.get_user_info("user-access", expected_subject: "user1")
    assert_equal "+85251234567", profile.phone_number
    assert_nil profile.phone_number_verified
    assert_equal "Bearer user-access", f.server.requests_to("/oauth/v1/userinfo").last.headers["authorization"]
    f.profile["sub"] = "other"
    assert_raises(LinkConsole::InvalidResponseError) do
      f.client.get_user_info("user-access", expected_subject: "user1")
    end
  end

  def test_rejects_invalid_claims_before_network
    cases = {
      "issuer" => ->(c, _) { c["iss"] = "https://evil.test" },
      "audience" => ->(c, _) { c["aud"] = "other-client" },
      "multiple audiences" => ->(c, _) { c["aud"] = %w[ios-client android-client] },
      "authorized party" => ->(c, _) { c["azp"] = "android-client" },
      "missing azp" => ->(c, _) { c.delete("azp") },
      "missing subject" => ->(c, _) { c.delete("sub") },
      "long subject" => ->(c, _) { c["sub"] = "s" * 256 },
      "nonce" => ->(c, _) { c["nonce"] = "x" * 43 },
      "refresh token" => ->(c, _) { c.delete("nonce") },
      "access token" => ->(c, _) { c["token_use"] = "access" },
      "expired" => ->(c, _) { c.merge!("iat" => NOW - 400, "exp" => NOW - 100) },
      "future" => ->(c, _) { c["iat"] = NOW + 100 },
      "missing expiration" => ->(c, _) { c.delete("exp") },
      "fractional time" => ->(c, _) { c["iat"] = NOW + 0.5 },
      "string time" => ->(c, _) { c["exp"] = (NOW + 300).to_s },
      "unsafe expiration" => ->(c, _) { c["exp"] = 9_007_199_254_740_992 },
      "not before" => ->(c, _) { c["nbf"] = NOW + 100 },
      "negative not before" => ->(c, _) { c["nbf"] = -1 },
      "jku" => ->(_, h) { h["jku"] = "https://evil.test/keys" },
      "critical" => ->(_, h) { h["crit"] = [] },
      "x5c" => ->(_, h) { h["x5c"] = [] },
      "wrong type" => ->(_, h) { h["typ"] = "at+jwt" },
      "wrong alg" => ->(_, h) { h["alg"] = "HS256" },
      "missing kid" => ->(_, h) { h.delete("kid") },
      "long kid" => ->(_, h) { h["kid"] = "k" * 129 }
    }
    cases.each do |name, change|
      f = fixture
      raw = f.token(&change)
      assert_raises(LinkConsole::InvalidIdTokenError, name) { f.client.verify_id_token(raw, NONCE) }
      assert_equal 0, f.calls, "#{name} fetched keys"
    end
  end

  def test_leeway_accepts_small_clock_skew
    f = fixture
    raw = f.token { |c, _| c.merge!("iat" => NOW + 30, "exp" => NOW + 330, "nbf" => NOW + 30) }
    assert_equal "user1", f.client.verify_id_token(raw, NONCE).subject
    f.now = Time.at(NOW + 329)
    assert_equal "user1", f.client.verify_id_token(raw, NONCE).subject
  end

  def test_cryptography_and_cache_rotation
    f = fixture
    f.client.verify_id_token(f.token, NONCE)
    other = OpenSSL::PKey.generate_key("ED25519")
    assert_raises(LinkConsole::InvalidIdTokenError) { f.client.verify_id_token(f.token(key: other), NONCE) }

    f.jwks["keys"] = [f.jwk("key2", other)]
    rotated = f.token(key: other) { |_, h| h["kid"] = "key2" }
    10.times do
      assert_raises(LinkConsole::InvalidIdTokenError) { f.client.verify_id_token(rotated, NONCE) }
    end
    assert_equal 2, f.calls, "unknown kid bypassed cooldown"

    f.now += 31
    f.client.verify_id_token(rotated, NONCE)
    assert_equal 4, f.calls, "keys did not rotate"

    f.now += 301
    f.status = 503
    rotated = f.token(key: other) { |_, h| h["kid"] = "key2" }
    assert_raises(LinkConsole::LoginKeySourceError) { f.client.verify_id_token(rotated, NONCE) }
    calls = f.calls
    assert_raises(LinkConsole::LoginKeySourceError) { f.client.verify_id_token(rotated, NONCE) }
    assert_equal calls, f.calls, "failed load retried before one second"
    f.status = 200
    f.now += 2
    f.client.verify_id_token(rotated, NONCE)
  end

  def test_tampered_signature_rejected
    f = fixture
    raw = f.token
    head, body, = raw.split(".")
    claims = JSON.parse(TestSupport.b64url_decode(body)).merge("sub" => "admin")
    forged_claims = TestSupport.b64url(JSON.generate(claims))
    assert_raises(LinkConsole::InvalidIdTokenError) do
      f.client.verify_id_token("#{head}.#{forged_claims}.#{raw.split('.').last}", NONCE)
    end
  end

  def test_untrusted_key_source
    changes = [
      ->(f) { f.discovery["issuer"] = "https://other.test" },
      ->(f) { f.discovery["jwks_uri"] = "https://other.test/keys" },
      ->(f) { f.discovery["id_token_signing_alg_values_supported"] = ["RS256"] },
      ->(f) { f.status = 302 },
      ->(f) { f.jwks["keys"] = f.jwks["keys"] * 2 },
      ->(f) { f.jwks["keys"] = [] },
      ->(f) { f.jwks["keys"][0]["d"] = "private" },
      ->(f) { f.jwks["keys"][0]["x"] = "bad" },
      ->(f) { f.jwks["keys"][0]["kty"] = "RSA" },
      ->(f) { f.jwks["keys"][0]["use"] = "enc" },
      ->(f) { f.jwks["keys"][0]["key_ops"] = %w[verify sign] },
      ->(f) { f.jwks["keys"][0]["x"] = "#{f.jwks['keys'][0]['x'][0..-2]}B" }
    ]
    changes.each_with_index do |change, index|
      f = fixture
      change.call(f)
      assert_raises(LinkConsole::LoginKeySourceError, "case #{index}") { f.client.verify_id_token(f.token, NONCE) }
    end
    f = fixture
    f.jwks["keys"][0]["key_ops"] = ["verify"]
    assert_equal "user1", f.client.verify_id_token(f.token, NONCE).subject
  end

  def test_invalid_inputs_make_no_request
    f = fixture
    ["", "opaque-access", "a" * 8193, "eyJhbGciOiJub25lIn0.e30.eA", nil].each do |raw|
      assert_raises(LinkConsole::InvalidIdTokenError) { f.client.verify_id_token(raw, NONCE) }
    end
    ["", "short", "n" * 257, "#{'n' * 40}!!"].each do |nonce|
      assert_raises(LinkConsole::InvalidIdTokenError) { f.client.verify_id_token(f.token, nonce) }
    end
    assert_equal 0, f.calls
  end

  # Regression: invalid UTF-8 or a foreign encoding raised ArgumentError /
  # Encoding::CompatibilityError instead of InvalidIdTokenError.
  def test_badly_encoded_token_or_nonce_is_invalid_id_token
    f = fixture
    token = f.token
    bad_tokens = ["#{token}\xFF".force_encoding(Encoding::UTF_8), "\xFF#{token}".b, token.encode(Encoding::UTF_16LE)]
    bad_nonces = ["#{NONCE}\xFF".force_encoding(Encoding::UTF_8), "#{NONCE}\xFF".b, NONCE.encode(Encoding::UTF_16LE)]
    bad_tokens.each { |raw| assert_raises(LinkConsole::InvalidIdTokenError) { f.client.verify_id_token(raw, NONCE) } }
    bad_nonces.each { |nonce| assert_raises(LinkConsole::InvalidIdTokenError) { f.client.verify_id_token(token, nonce) } }
    assert_equal 0, f.calls
    head, claims, signature = token.split(".")
    claims = b64url(b64url_decode(claims).sub('"user1"', '"\\ud800"')) # a lone surrogate escape
    assert_raises(LinkConsole::InvalidIdTokenError) { f.client.verify_id_token("#{head}.#{claims}.#{signature}", NONCE) }
    assert_equal "user1", f.client.verify_id_token(token.b.freeze, NONCE.b).subject
  end

  def test_badly_encoded_key_documents_are_key_source_errors
    f = fixture
    server = serve { [200, TestSupport::JSON_TYPE, "{\"issuer\":\"\xFF\"}".b] }
    client = LinkConsole::LoginClient.new(issuer: ISSUER, api_base_url: server.url, client_ids: ["ios-client"],
                                          clock: -> { Time.at(NOW) })
    assert_raises(LinkConsole::LoginKeySourceError) { client.verify_id_token(f.token, NONCE) }
  end

  def test_invalid_configuration
    ["", "http://public.test", "https://user:pass@example.test", "#{ISSUER}/path", "#{ISSUER}/", "#{ISSUER}?",
     "#{ISSUER}#x", "https://exa mple.test", nil].each do |origin|
      assert_raises(LinkConsole::InvalidLoginConfigError, origin.inspect) do
        LinkConsole::LoginClient.new(issuer: origin, client_ids: ["ios-client"])
      end
    end
    [[], ["a" * 41], [" ios"], [""], ["x"] * 33, "ios-client", [1]].each do |ids|
      assert_raises(LinkConsole::InvalidLoginConfigError, ids.inspect) do
        LinkConsole::LoginClient.new(issuer: ISSUER, client_ids: ids)
      end
    end
    assert_raises(LinkConsole::InvalidLoginConfigError) do
      LinkConsole::LoginClient.new(issuer: ISSUER, api_base_url: "https://regional.example.test/v1", client_ids: ["a"])
    end
    assert_kind_of LinkConsole::ConfigError, LinkConsole::InvalidLoginConfigError.new
    assert LinkConsole::LoginClient.new(issuer: "http://localhost:8080", client_ids: ["a"])
  end

  def test_device_trust_is_optional_and_never_rejects
    cases = [
      ["verified", LinkConsole::DeviceTrust::VERIFIED], ["unlocked", LinkConsole::DeviceTrust::UNLOCKED],
      ["mismatch", LinkConsole::DeviceTrust::MISMATCH], ["none", LinkConsole::DeviceTrust::NONE],
      %w[a_later_level a_later_level], [nil, ""], [7, ""], [true, ""], [{ "level" => "verified" }, ""],
      ["Not A Level", ""], ["", ""], ["a" * 33, ""]
    ]
    f = fixture
    cases.each do |claim, want|
      raw = f.token do |c, _|
        c["device_trust"] = claim unless claim.nil?
        c["some_future_claim"] = { "version" => 2 }
      end
      claims = f.client.verify_id_token(raw, NONCE)
      assert_equal [want, "user1"], [claims.device_trust, claims.subject], claim.inspect
    end
  end
end
