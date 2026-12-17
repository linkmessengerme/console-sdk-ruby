# frozen_string_literal: true

require_relative "test_helper"

class OTPTest < LinkTestCase
  PATH = "/sdk/v1/otp/send"

  def test_normalizes_phone_and_sends_bearer
    server, = product_server do
      json(200, { request_id: "req_123", phone: "+85251234567", status: "queued" })
    end
    response = client_for(server).otp.send_code(phone: "85251234567", code: "123456",
                                                idempotency_key: "signup:user-123:attempt-1")
    request = server.requests_to(PATH).first
    assert_equal "+85251234567", request.json["phone"]
    assert_equal "Bearer test-token", request.headers["authorization"]
    assert_equal "signup:user-123:attempt-1", request.headers["idempotency-key"]
    assert_nil request.headers["x-link-signature"]
    assert_equal "+85251234567", response.phone
    assert_equal "req_123", response.request_id
    assert_predicate response, :frozen?
  end

  def test_passes_locale_template_and_variables
    server, = product_server do
      json(200, { request_id: "req_123", phone: "+85251234567", status: "queued",
                  template_used: "tpl_a1b2c3d4e5f6g7h8", locale_used: "en" })
    end
    response = client_for(server).otp.send_code(
      phone: "+85251234567", code: "123456", locale: LinkConsole::OTP::Locale::ENGLISH,
      template_id: "tpl_a1b2c3d4e5f6g7h8", variables: { name: "Test User" }
    )
    body = server.requests_to(PATH).first.json
    assert_equal "en", body["locale"]
    assert_equal "tpl_a1b2c3d4e5f6g7h8", body["template_id"]
    assert_equal({ "name" => "Test User" }, body["variables"])
    assert_equal %w[tpl_a1b2c3d4e5f6g7h8 en], [response.template_used, response.locale_used]
  end

  def test_omits_empty_locale_and_generates_key
    server, = product_server { json(200, { request_id: "req_123", status: "queued" }) }
    response = client_for(server).otp.send_code(phone: "+85298765432", code: "ab12", locale: " ", variables: {})
    request = server.requests_to(PATH).first
    refute_includes request.body, '"locale"'
    refute_includes request.body, '"variables"'
    assert LinkConsole::Idempotency.valid?(request.headers["idempotency-key"])
    assert_equal "+85298765432", response.phone
    assert_nil response.template_used
  end

  def test_rejects_invalid_input_before_io
    server, = product_server { [500, {}, "unexpected request"] }
    client = client_for(server)
    error = assert_raises(LinkConsole::ValidationError) { client.otp.send_code(phone: "bad phone", code: "123456") }
    assert_equal "phone must contain 8-15 digits and may start with +", error.message
    ["+0123456789", "1234567", "+1234567890123456"].each do |phone|
      assert_raises(LinkConsole::ValidationError) { client.otp.send_code(phone: phone, code: "123456") }
    end
    ["123", "12345678901", "12 34"].each do |code|
      assert_raises(LinkConsole::ValidationError) { client.otp.send_code(phone: "+85251234567", code: code) }
    end
    assert_raises(LinkConsole::ValidationError) do
      client.otp.send_code(phone: "+85251234567", code: "123456", idempotency_key: "bad key")
    end
    assert_raises(LinkConsole::ValidationError) do
      client.otp.send_code(phone: "+85251234567", code: "123456", variables: { name: 1 })
    end
    assert_empty server.requests
  end
end
