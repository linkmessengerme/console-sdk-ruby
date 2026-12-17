# frozen_string_literal: true

require_relative "test_helper"

class PaymentsTest < LinkTestCase
  P = LinkConsole::Payments
  MAX_INT64 = 9_223_372_036_854_775_807
  BIG = 9_007_199_254_740_993

  # Calls the service method named in the fixture with kwargs built from the
  # fixture's wire request.
  def call_payment(client, name, request)
    payments = client.payments
    case name
    when "CreateOrder"
      product = request["product"]
      payment = request["payment"]
      payments.create_order(
        app_id: request["app_id"], operation_id: request["operation_id"],
        merchant_order_id: request["merchant_order_id"], buyer_sub: request["buyer_sub"],
        product: P::ProductSnapshot.new(sku: product["sku"], version: Integer(product["version"]),
                                        name: product["name"], kind: product["kind"]),
        payment: { amount_minor: Integer(payment["amount_minor"]), currency: payment["currency"],
                   method: payment["method"] },
        test_outcome: request["test_outcome"]
      )
    when "GetOrder" then payments.get_order(app_id: request["app_id"], order_id: request["order_id"])
    when "GetOrderByMerchantReference"
      payments.get_order_by_merchant_reference(app_id: request["app_id"],
                                               merchant_order_id: request["merchant_order_id"])
    when "CancelOrder"
      payments.cancel_order(app_id: request["app_id"], order_id: request["order_id"],
                            operation_id: request["operation_id"])
    when "RecordFulfillment"
      payments.record_fulfillment(
        app_id: request["app_id"], order_id: request["order_id"], operation_id: request["operation_id"],
        receipt_id: request["receipt_id"], sku: request["sku"], product_version: Integer(request["product_version"]),
        buyer_sub: request["buyer_sub"]
      )
    else flunk "unknown method #{name}"
    end
  end

  def order_of(response)
    response.respond_to?(:checkout) ? response.checkout&.order : response.order
  end

  def test_contract_round_trip
    payment_fixtures["cases"].each do |name, fixture|
      server, minted = product_server { json(200, fixture["response"]) }
      response = call_payment(client_for(server), name, fixture["request"])
      sent = server.requests_to(fixture["path"])
      assert_equal 1, sent.length, name
      request = sent.first
      assert_equal "POST", request.http_method
      assert_equal ["Bearer test-token", "application/json", "application/json"],
                   request.headers.values_at("authorization", "accept", "content-type")
      assert_nil request.headers["idempotency-key"], name
      assert_equal fixture["request"], request.json, name
      assert_equal({ "payments" => 1 }, minted)

      order = order_of(response)
      assert_equal MAX_INT64, order.product.version
      assert_equal BIG, order.offer.amount_minor
      assert_equal MAX_INT64, order.offer.version
      assert_equal BIG, order.revision
      assert_equal 123_456_789, order.created_at.nsec
      assert_equal Time.utc(2026, 10, 28, 0, 30, 0), order.expires_at.round
      assert_equal "test_method", order.offer.payment_method
      assert_equal P::Environment::TEST, order.environment
      if name == "CreateOrder"
        refute response.checkout.method_available, "omitted bool must default to false"
        assert_equal "55555555-5555-4555-8555-555555555555", response.checkout.checkout_session_id
      end
      assert_equal name == "RecordFulfillment", !order.paid_at.nil?, name
    end
  end

  def test_int64_accepts_json_numbers_and_unknown_enums
    response = Marshal.load(Marshal.dump(payment_fixtures["cases"]["GetOrder"]["response"]))
    response["order"]["revision"] = 7
    response["order"]["status"] = "ORDER_STATUS_FROM_THE_FUTURE"
    server, = product_server { json(200, response) }
    order = client_for(server).payments.get_order(app_id: "a", order_id: "o").order
    assert_equal 7, order.revision
    assert_equal "ORDER_STATUS_FROM_THE_FUTURE", order.status
  end

  def test_invalid_response_shapes
    order = payment_fixtures["cases"]["GetOrder"]["response"]["order"]
    [
      ["GetOrder", {}],
      ["GetOrder", { "order" => order.merge("revision" => "12.5") }],
      ["GetOrder", { "order" => order.merge("revision" => "9223372036854775808") }],
      ["GetOrder", { "order" => order.merge("created_at" => "yesterday") }],
      ["GetOrder", { "order" => order.merge("status" => 3) }],
      ["CreateOrder", { "result" => "CREATE_ORDER_RESULT_CODE_OK" }],
      ["CreateOrder", { "result" => "CREATE_ORDER_RESULT_CODE_UNSPECIFIED" }],
      ["CreateOrder", { "result" => "CREATE_ORDER_RESULT_CODE_OK", "checkout" => { "order" => order } }],
      ["CancelOrder", { "result" => "CANCEL_ORDER_RESULT_CODE_OK" }],
      ["CancelOrder", {}],
      ["RecordFulfillment", { "result" => "RECORD_FULFILLMENT_RESULT_CODE_FULFILLMENT_CONFLICT" }]
    ].each do |name, body|
      server, = product_server { json(200, body) }
      assert_raises(LinkConsole::InvalidResponseError, "#{name} #{body.keys}") do
        call_payment(client_for(server), name, payment_fixtures["cases"][name]["request"])
      end
    end
  end

  def test_business_results_are_not_errors_or_retries
    payment_fixtures["business"].each do |name, results|
      results.each do |body|
        server, = product_server { json(200, body) }
        response = call_payment(client_for(server, retry_config: fast_retries), name,
                                payment_fixtures["cases"][name]["request"])
        assert_equal body["result"], response.result
        assert_equal 1, server.requests_to(payment_fixtures["cases"][name]["path"]).length
        if body.key?("order")
          refute_nil response.order
        elsif response.respond_to?(:order)
          assert_nil response.order, "absent order was fabricated"
        else
          assert_nil response.checkout
        end
      end
    end
  end

  def test_proto_errors
    payment_fixtures["errors"].each do |fixture|
      status = fixture["status"]
      server, = product_server { json(status, fixture["body"]) }
      error = assert_raises(LinkConsole::APIError) do
        call_payment(client_for(server), "GetOrder", payment_fixtures["cases"]["GetOrder"]["request"])
      end
      assert_equal [status, "req-payments", "payment request rejected", "trace-payments"],
                   [error.status_code, error.request_id, error.api_message, error.details["trace_id"]]
      assert_equal fixture["body"]["code"], error.code
      assert_equal [401, 403].include?(status), error.is_a?(LinkConsole::AuthenticationError), status
      assert_equal status == 429, error.is_a?(LinkConsole::RateLimitError), status
      assert_equal "9007199254740993", error.details["rate_limit"]["limit"] if status == 429
      assert_equal 1, error.details["field_violations"].length if status == 422
      refute error.details.key?("rate_limit") unless status == 429
    end
  end

  def test_scopes_concurrent_cache_and_retry_with_unchanged_body
    fixture = payment_fixtures["cases"]["CreateOrder"]
    retry_phase = false
    phase_calls = 0
    bodies = []
    lock = Mutex.new
    server, minted = product_server(per_scope: true) do |request|
      if request.path == "/sdk/v1/otp/send"
        next json(500, {}) unless request.headers["authorization"] == "Bearer otp-1"

        next json(200, { status: "sent" })
      end
      next json(500, {}) unless request.headers["authorization"].start_with?("Bearer payments-")

      status = lock.synchronize do
        next 200 unless retry_phase

        phase_calls += 1
        bodies << request.body
        { 1 => 503, 2 => 401 }.fetch(phase_calls, 200)
      end
      case status
      when 503 then json(503, { code: "ERROR_CODE_UNAVAILABLE" })
      when 401 then json(401, { code: "ERROR_CODE_UNAUTHENTICATED" })
      else json(200, fixture["response"])
      end
    end
    client = client_for(server, retry_config: fast_retries)
    12.times.map do |i|
      Thread.new do
        if i.even?
          client.otp.send_code(phone: "85251234567", code: "123456")
        else
          call_payment(client, "CreateOrder", fixture["request"])
        end
      end
    end.each(&:join)
    lock.synchronize { retry_phase = true }
    call_payment(client, "CreateOrder", fixture["request"])
    client.otp.send_code(phone: "85251234567", code: "123456")
    assert_equal({ "otp" => 1, "payments" => 2 }, minted)
    assert_equal 3, bodies.length
    assert_equal 1, bodies.uniq.length
  end

  def test_invalid_mutation_rejected_before_io
    server, = product_server { [500, {}, "unexpected request"] }
    client = client_for(server)
    request = payment_fixtures["cases"]["CreateOrder"]["request"]
    valid = {
      app_id: request["app_id"], operation_id: request["operation_id"], merchant_order_id: "m", buyer_sub: "b",
      product: { sku: "coins-100", version: 1, name: "100 coins", kind: P::ProductKind::CONSUMABLE },
      payment: P::PaymentTerms.new(amount_minor: 1250, currency: "XTS", payment_method: "test_method")
    }
    [
      { operation_id: "" }, { operation_id: "00000000-0000-0000-0000-000000000000" },
      { operation_id: "44444444-4444-4444-8444-44444444444A" }, { product: nil }, { payment: nil },
      { product: valid[:product].merge(version: 0) }, { product: valid[:product].merge(version: MAX_INT64 + 1) },
      { payment: P::PaymentTerms.new(amount_minor: -1, currency: "XTS", payment_method: "m") },
      { payment: P::PaymentTerms.new(amount_minor: 12.5, currency: "XTS", payment_method: "m") }
    ].each do |change|
      assert_raises(LinkConsole::ValidationError, change.inspect) { client.payments.create_order(**valid, **change) }
    end
    error = assert_raises(LinkConsole::ValidationError) do
      client.payments.cancel_order(app_id: "a", order_id: "o", operation_id: "")
    end
    assert_equal "invalid payment request", error.message
    assert_raises(LinkConsole::ValidationError) do
      client.payments.record_fulfillment(app_id: "a", order_id: "o", operation_id: request["operation_id"],
                                         receipt_id: "r", sku: "s", product_version: 0, buyer_sub: "b")
    end
    assert_empty server.requests
  end
end
