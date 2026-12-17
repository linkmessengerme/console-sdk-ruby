# frozen_string_literal: true

require_relative "test_helper"

# Regression: malformed bytes in caller input or responses must raise SDK
# errors, never ArgumentError, Encoding::CompatibilityError or
# JSON::GeneratorError.
class EncodingTest < LinkTestCase
  BAD = {
    "invalid UTF-8" => "a\xFF".dup.force_encoding(Encoding::UTF_8).freeze,
    "invalid binary" => "a\xFF".b.freeze,
    "UTF-16" => "+85251234567".encode(Encoding::UTF_16LE).freeze,
    "Windows-1251" => "\xC0\xC1".dup.force_encoding(Encoding::Windows_1251).freeze
  }.freeze
  UUID = "123e4567-e89b-12d3-a456-426614174000"
  MINI_TOKEN = "ma_#{'a' * 43}".freeze
  PHONE = "+85251234567"

  def silent_server
    server, = product_server { [500, {}, "unexpected request"] }
    server
  end

  def assert_each_bad(error_class, server)
    BAD.each do |label, value|
      yield(value).each_with_index do |call, index|
        assert_raises(error_class, "#{label} ##{index}") { call.call }
      end
    end
    assert_empty(server.requests.reject { |request| request.path == "/oauth/v1/token" })
  end

  def test_otp_inputs
    server = silent_server
    otp = client_for(server).otp
    assert_each_bad(LinkConsole::ValidationError, server) do |bad|
      [-> { otp.send_code(phone: bad, code: "1234") },
       -> { otp.send_code(phone: PHONE, code: bad) },
       -> { otp.send_code(phone: PHONE, code: "1234", locale: bad) },
       -> { otp.send_code(phone: PHONE, code: "1234", template_id: bad) },
       -> { otp.send_code(phone: PHONE, code: "1234", variables: { "name" => bad }) },
       -> { otp.send_code(phone: PHONE, code: "1234", variables: { bad => "x" }) },
       -> { otp.send_code(phone: PHONE, code: "1234", idempotency_key: bad) }]
    end
  end

  def test_user_info_inputs
    server = silent_server
    client = client_for(server)
    assert_each_bad(LinkConsole::ValidationError, server) do |bad|
      [-> { client.login.get_user_info(bad) },
       -> { client.login.get_user_info("token", expected_subject: bad) },
       -> { client.mini_apps.get_user_info(bad) },
       -> { client.mini_apps.get_user_info(MINI_TOKEN, expected_subject: bad) }]
    end
  end

  def test_payments_inputs
    server = silent_server
    payments = client_for(server).payments
    create = lambda do |**change|
      payments.create_order(app_id: "app", operation_id: UUID, merchant_order_id: "m-1", buyer_sub: "buyer",
                            product: { sku: "gold", version: 1 }, payment: { amount_minor: 100 }, **change)
    end
    assert_each_bad(LinkConsole::ValidationError, server) do |bad|
      [-> { create.call(app_id: bad) }, -> { create.call(operation_id: bad) },
       -> { create.call(product: { sku: bad, version: 1 }) }, -> { create.call(product: { bad => 1, version: 1 }) },
       -> { create.call(product: { 1 => "x", version: 1 }) },
       -> { create.call(payment: { amount_minor: 1, method: bad }) }, -> { create.call(test_outcome: bad) },
       -> { payments.get_order(app_id: "app", order_id: bad) },
       -> { payments.get_order_by_merchant_reference(app_id: "app", merchant_order_id: bad) },
       -> { payments.cancel_order(app_id: "app", order_id: "o", operation_id: bad) },
       lambda {
         payments.record_fulfillment(app_id: "app", order_id: "o", operation_id: UUID, receipt_id: bad, sku: "gold",
                                     product_version: 1, buyer_sub: "buyer")
       }]
    end
  end

  def test_receipts_inputs
    server = silent_server
    receipts = client_for(server).receipts
    create = lambda do |**change|
      receipts.create(kind: LinkConsole::Receipts::Kind::SALE, phone: PHONE, currency: "USD", locale: "en-US",
                      total: 1, external_id: "o-1", **change)
    end
    line = { name: "Tea", qty: 1, unit_price: 1, amount: 1 }
    assert_each_bad(LinkConsole::ValidationError, server) do |bad|
      [-> { create.call(phone: bad) }, -> { create.call(kind: bad) }, -> { create.call(external_id: bad) },
       -> { create.call(currency: bad) }, -> { create.call(locale: bad) },
       -> { create.call(phone: nil, miniapp_subject: { app_id: bad, sub: "s" }) },
       -> { create.call(total: nil, lines: [line.merge(name: bad)]) },
       -> { create.call(total: nil, lines: [line.merge(bad => 1)]) },
       -> { create.call(total: nil, lines: [line.merge(7 => 1)]) },
       -> { create.call(due_at: bad) }, -> { create.call(payment: { method: bad }) },
       -> { create.call(idempotency_key: bad) },
       -> { receipts.mark_invoice_paid(receipt_id: bad) },
       -> { receipts.cancel_invoice(external_id: "e-1", reason: bad) },
       -> { receipts.get(bad) }, -> { receipts.get_by_external_id(bad) }]
    end
  end

  def test_helpers_return_false_for_bad_input
    BAD.each_value do |bad|
      refute LinkConsole::Idempotency.valid?(bad)
      refute LinkConsole::Internal::UserTransport.valid_token?(bad)
      refute LinkConsole::MiniAppsService.valid_token?(bad)
    end
    assert LinkConsole::Idempotency.valid?("key-1".b)
    assert_equal PHONE, LinkConsole::OTP::Service.normalize_phone(PHONE.b)
  end

  def test_utf8_input_in_other_representations_is_accepted
    server, = product_server { json(200, { request_id: "r", status: "queued" }) }
    response = client_for(server).otp.send_code(phone: PHONE.encode(Encoding::US_ASCII), code: "1234".b,
                                                variables: { "name" => "Ä".b })
    assert_equal "queued", response.status
    assert_equal({ "name" => "Ä" }, server.requests_to("/sdk/v1/otp/send").last.json["variables"])
  end

  def test_configuration_inputs
    BAD.each do |label, bad|
      [-> { LinkConsole::Client.new(client_id: bad, private_key: private_pem, base_url: "https://api.example.test") },
       -> { LinkConsole::Client.new(client_id: CLIENT_ID, private_key: bad, base_url: "https://api.example.test") },
       -> { LinkConsole::Client.new(client_id: CLIENT_ID, private_key: private_pem, base_url: bad) },
       lambda {
         LinkConsole::Client.new(client_id: CLIENT_ID, private_key: private_pem, base_url: "https://api.example.test",
                                 user_agent_suffix: bad)
       },
       -> { LinkConsole::Client.from_json(bad) },
       lambda {
         LinkConsole::Credentials.from_hash("type" => "link_oauth_client", "client_id" => bad,
                                            "private_key" => private_pem, "api_base_url" => "https://api.example.test")
       },
       -> { LinkConsole::LoginClient.new(issuer: bad, client_ids: ["c"]) },
       -> { LinkConsole::LoginClient.new(issuer: "https://issuer.example.test", client_ids: [bad]) }]
        .each_with_index do |call, index|
        assert_raises(LinkConsole::ConfigError, "#{label} ##{index}") { call.call }
      end
    end
  end

  def test_invalid_utf8_success_body_is_invalid_response
    ["{\"request_id\":\"\xFF\",\"status\":\"queued\"}".b, "{\"\xFF\":1}".b,
     '{"request_id":"\ud800","status":"queued"}'].each do |body|
      server, = product_server { [200, TestSupport::JSON_TYPE, body] }
      assert_raises(LinkConsole::InvalidResponseError, body.inspect) do
        client_for(server).otp.send_code(phone: PHONE, code: "1234")
      end
    end
    server, = product_server { [200, TestSupport::JSON_TYPE, "{\"order\":{\"revision\":\"1\xFF\"}}".b] }
    assert_raises(LinkConsole::InvalidResponseError) { client_for(server).payments.get_order(app_id: "a", order_id: "o") }
  end

  def test_invalid_utf8_error_body_is_api_error
    body = "{\"error\":{\"code\":\"BAD_\xFF\",\"message\":\"m\xFE\"}}".b
    server, = product_server { [400, TestSupport::JSON_TYPE, body] }
    error = assert_raises(LinkConsole::APIError) { client_for(server).otp.send_code(phone: PHONE, code: "1234") }
    assert_equal ["BAD_�", "m�"], [error.code, error.api_message]
    assert_predicate error.message, :valid_encoding?

    body = "{\"result\":\"CREATE_RECEIPT_RESULT_CODE_RECIPIENT_NOT_FOUND\",\"detail\":\"\xFF\"}".b
    server, = product_server { [404, TestSupport::JSON_TYPE, body] }
    assert_raises(LinkConsole::RecipientNotFoundError) do
      client_for(server).receipts.create(kind: LinkConsole::Receipts::Kind::SALE, phone: PHONE, currency: "USD",
                                         locale: "en-US", total: 1, external_id: "o-1")
    end
  end

  def test_invalid_utf8_token_response
    server = serve { [200, TestSupport::JSON_TYPE, "{\"access_token\":\"t\xFF\",\"expires_in\":900}".b] }
    assert_raises(LinkConsole::AuthenticationError) { client_for(server).otp.send_code(phone: PHONE, code: "1234") }
    server = serve { [400, TestSupport::JSON_TYPE, "{\"error\":\"invalid_client\",\"error_description\":\"\xFF\"}".b] }
    error = assert_raises(LinkConsole::AuthenticationError) do
      client_for(server).otp.send_code(phone: PHONE, code: "1234")
    end
    assert_equal "INVALID_CLIENT", error.code
  end

  def test_invalid_utf8_user_info_strings
    server = serve { [200, TestSupport::JSON_TYPE, "{\"sub\":\"u1\",\"phone_number\":\"+8525\xFF\"}".b] }
    assert_raises(LinkConsole::InvalidResponseError) { client_for(server).login.get_user_info("token") }
  end
end
