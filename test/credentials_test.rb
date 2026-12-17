# frozen_string_literal: true

require_relative "test_helper"
require "tmpdir"

class CredentialsTest < LinkTestCase
  def key_file(overrides = {})
    fields = {
      "type" => "link_oauth_client",
      "client_id" => CLIENT_ID,
      "private_key" => private_pem,
      "api_base_url" => "https://api-sdk.example.test",
      "token_url" => "https://api-sdk.example.test/oauth/v1/token",
      "issuer" => "https://api-sdk.example.test",
      "environment" => "live",
      "project_id" => "11111111-1111-1111-1111-111111111111"
    }
    overrides.each { |name, value| value.nil? ? fields.delete(name) : fields[name] = value }
    JSON.generate(fields)
  end

  def test_valid_oauth_client_file
    creds = LinkConsole::Credentials.from_json(key_file)
    assert_equal CLIENT_ID, creds.client_id
    assert_equal "https://api-sdk.example.test/oauth/v1/token", creds.token_url
    assert_equal "https://api-sdk.example.test", creds.issuer
    assert_equal "ED25519", creds.private_key.oid
  end

  def test_from_file_and_info_never_expose_key
    Dir.mktmpdir do |dir|
      path = File.join(dir, "key.json")
      File.write(path, key_file)
      client = LinkConsole::Client.from_file(path)
      info = client.credentials_info
      assert_equal ["link_oauth_client", CLIENT_ID, "11111111-1111-1111-1111-111111111111", "live",
                    "https://api-sdk.example.test"],
                   [info.type, info.client_id, info.project_id, info.environment, info.api_base_url]
      refute_includes info.to_h.values.join, "PRIVATE KEY"
      refute_includes client.inspect, "PRIVATE"
      refute_includes LinkConsole::Credentials.from_file(path).inspect, "PRIVATE"
    end
  end

  def test_derives_token_url_and_issuer
    creds = LinkConsole::Credentials.from_json(key_file("token_url" => nil, "issuer" => nil,
                                                        "api_base_url" => " https://api-sdk.example.test/ "))
    assert_equal "https://api-sdk.example.test/oauth/v1/token", creds.token_url
    assert_equal "https://api-sdk.example.test", creds.issuer
  end

  def test_base_url_override_keeps_issuer
    client = LinkConsole::Client.from_json(key_file, base_url: "https://regional.example.test/")
    assert_equal "https://regional.example.test", client.credentials_info.api_base_url
  end

  def test_rejects_wrong_type
    assert_raises(LinkConsole::ConfigError) { LinkConsole::Credentials.from_json(key_file("type" => "service_key")) }
  end

  def test_rejects_missing_client_id
    assert_raises(LinkConsole::ConfigError) { LinkConsole::Credentials.from_json(key_file("client_id" => nil)) }
  end

  def test_requires_api_base_url
    assert_raises(LinkConsole::ConfigError) do
      LinkConsole::Credentials.from_json(key_file("api_base_url" => nil, "token_url" => nil, "issuer" => nil))
    end
  end

  def test_rejects_invalid_urls
    ["ftp://api.example.test", "https://", "https://api.example.test/#frag"].each do |url|
      assert_raises(LinkConsole::ConfigError, url) { LinkConsole::Credentials.from_json(key_file("api_base_url" => url)) }
    end
  end

  def test_rejects_bad_private_key_without_leaking
    bad = "totally-not-a-pem-private-key"
    error = assert_raises(LinkConsole::ConfigError) { LinkConsole::Credentials.from_json(key_file("private_key" => bad)) }
    refute_includes error.message, bad
    garbage = "-----BEGIN PRIVATE KEY-----\nc2VjcmV0LW1hdGVyaWFs\n-----END PRIVATE KEY-----\n"
    error = assert_raises(LinkConsole::ConfigError) do
      LinkConsole::Credentials.from_json(key_file("private_key" => garbage))
    end
    refute_includes error.message, "c2VjcmV0"
    assert_nil error.cause
  end

  def test_rejects_non_ed25519_key
    rsa = OpenSSL::PKey::RSA.new(2048).private_to_pem
    assert_raises(LinkConsole::ConfigError) { LinkConsole::Credentials.from_json(key_file("private_key" => rsa)) }
  end

  def test_rejects_invalid_json_and_missing_file
    assert_raises(LinkConsole::ConfigError) { LinkConsole::Credentials.from_json("{") }
    assert_raises(LinkConsole::ConfigError) { LinkConsole::Credentials.from_file(File.join(Dir.tmpdir, "missing.json")) }
  end

  def test_programmatic_client_requires_base_url
    assert_raises(LinkConsole::ConfigError) do
      LinkConsole::Client.new(client_id: CLIENT_ID, private_key: private_pem, base_url: " ")
    end
  end
end

class IdempotencyTest < LinkTestCase
  def test_generated_key_is_valid_uuid_v4
    key = LinkConsole.new_idempotency_key
    assert LinkConsole::Idempotency.valid?(key)
    assert_match(/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/, key)
  end

  def test_rejects_spaces
    refute LinkConsole::Idempotency.valid?("bad key")
    refute LinkConsole::Idempotency.valid?("a" * 256)
    assert LinkConsole::Idempotency.valid?(" signup:user-123:attempt_1 ")
  end
end
