# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)

require "json"
require "openssl"
require "minitest/autorun"
require "link_console_sdk"
require_relative "support/fake_server"

module TestSupport
  CLIENT_ID = "lk_client_test01"
  JSON_TYPE = { "Content-Type" => "application/json" }.freeze
  FIXTURES = File.expand_path("fixtures", __dir__)

  module_function

  def private_key
    @private_key ||= OpenSSL::PKey.generate_key("ED25519")
  end

  def private_pem
    private_key.private_to_pem
  end

  def json(status, value, headers = {})
    [status, JSON_TYPE.merge(headers), value.is_a?(String) ? value : JSON.generate(value)]
  end

  def b64url(bytes)
    LinkConsole::Internal::Codec.b64url(bytes)
  end

  def b64url_decode(text)
    LinkConsole::Internal::Codec.b64url_decode(text)
  end

  # Raw 32-byte Ed25519 public key.
  def raw_public_key(key)
    key.public_to_der[-32..]
  end

  def payment_fixtures
    @payment_fixtures ||= JSON.parse(File.read(File.join(FIXTURES, "payments.json")))
  end
end

# Base test case: starts fake servers and closes them after each test.
class LinkTestCase < Minitest::Test
  include TestSupport

  def teardown
    (@servers || []).each(&:close)
    super
  end

  def serve(&)
    server = FakeServer.new(&)
    (@servers ||= []) << server
    server
  end

  # A server answering the token endpoint with "test-token" (or a per-scope
  # counter when +per_scope+), delegating other paths to the block.
  def product_server(per_scope: false, &product)
    minted = Hash.new(0)
    lock = Mutex.new
    server = serve do |request|
      if request.path == "/oauth/v1/token"
        scope = request.form["scope"]
        count = lock.synchronize { minted[scope] += 1 }
        token = per_scope ? "#{scope}-#{count}" : "test-token"
        json(200, { access_token: token, token_type: "Bearer", expires_in: 900, scope: scope })
      else
        product.call(request)
      end
    end
    [server, minted]
  end

  def client_for(server, **options)
    options = { retry_config: LinkConsole::RetryConfig.none, sleeper: ->(_) {} }.merge(options)
    LinkConsole::Client.new(client_id: CLIENT_ID, private_key: private_pem, base_url: server.url, **options)
  end

  def fast_retries(max = 2)
    LinkConsole::RetryConfig.new(max_retries: max, initial_backoff: 0.001, max_backoff: 0.001)
  end
end
