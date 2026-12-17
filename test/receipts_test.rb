# frozen_string_literal: true

require_relative "test_helper"

class ReceiptsTest < LinkTestCase
  R = LinkConsole::Receipts
  RECEIPT_ID = "0b6c1d36-9a4e-4d3c-8f55-0a5b1f7a2c10"
  REF = { "id" => RECEIPT_ID, "number" => "A-1", "kind" => "RECEIPT_KIND_SALE", "state" => "paid", "revision" => 1,
          "delivery_status" => "queued", "verify_url" => "https://verify.example/r/abc",
          "issued_at" => "2026-12-01T10:00:00Z" }.freeze
  UUID_V4 = /\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/

  # A server answering every receipts call with status/body; checks the token scope.
  def receipts_server(status, body)
    server, minted = product_server(per_scope: true) { json(status, body) }
    @minted = minted
    server
  end

  def receipt_calls(server)
    server.requests.reject { |request| request.path == "/oauth/v1/token" }
  end

  def sample_create
    { external_id: "order-1", kind: R::Kind::SALE, phone: "+15555550100", currency: "USD", locale: "en-US",
      lines: [R::Line.new(name: "Green tea", qty: 2, unit_price: 450, amount: 900)], delivery_fee: 100 }
  end

  def test_create_sends_idempotency_key_and_scope
    server = receipts_server(200, { result: R::CreateResult::OK, receipt: REF })
    ref = client_for(server).receipts.create(**sample_create)
    calls = receipt_calls(server)
    assert_equal 1, calls.length
    call = calls.first
    assert_equal ["POST", "/sdk/v1/receipts", "Bearer receipts-1", "application/json"],
                 [call.http_method, call.path, call.headers["authorization"], call.headers["content-type"]]
    assert_equal({ "receipts" => 1 }, @minted)
    assert_equal LinkConsole::Idempotency.from_external_id("order-1"), call.headers["idempotency-key"]
    body = call.json
    assert_equal ["RECEIPT_KIND_SALE", "+15555550100", "100", "USD", "en-US"],
                 body.values_at("kind", "phone", "delivery_fee", "currency", "locale")
    assert_equal({ "name" => "Green tea", "qty" => 2, "unit_price" => "450", "amount" => "900" }, body["lines"].first)
    %w[discount total miniapp_subject due_at payment].each do |absent|
      refute body.key?(absent), "#{absent} must be omitted: #{body}"
    end
    assert_equal [RECEIPT_ID, R::Kind::SALE, "queued", 1, "A-1", "https://verify.example/r/abc"],
                 [ref.id, ref.kind, ref.delivery_status, ref.revision, ref.number, ref.verify_url]
    assert_equal Time.utc(2026, 12, 1, 10), ref.issued_at
  end

  def test_create_encodes_optional_fields
    server = receipts_server(200, { result: R::CreateResult::OK, receipt: REF })
    client_for(server).receipts.create(
      kind: R::Kind::INVOICE, miniapp_subject: { app_id: "app-1", sub: "user-1" }, currency: "USD", locale: "en-US",
      lines: [{ name: "Tea", pack: "100 g", qty: 2.5, unit_price: 500, amount: 1250 }], discount: 50, total: 0,
      payment: R::PaymentInfo.new(payment_method: R::PaymentMethod::CARD_ONLINE, label: "Visa 4242"),
      due_at: Time.utc(2026, 12, 31, 0, 0, 0, 123_456.789r), purpose: "order", idempotency_key: " order-1:v1 "
    )
    call = receipt_calls(server).first
    body = call.json
    assert_equal "order-1:v1", call.headers["idempotency-key"]
    assert_equal({ "app_id" => "app-1", "sub" => "user-1" }, body["miniapp_subject"])
    assert_equal({ "name" => "Tea", "pack" => "100 g", "qty" => 2.5, "unit_price" => "500", "amount" => "1250" },
                 body["lines"].first)
    assert_equal ["50", "0", "2026-12-31T00:00:00.123456789Z", "USD", "en-US", "order"],
                 body.values_at("discount", "total", "due_at", "currency", "locale", "purpose")
    assert_equal({ "method" => "PAYMENT_METHOD_CARD_ONLINE", "label" => "Visa 4242" }, body["payment"])
    refute body.key?("delivery_fee")
    refute body.key?("phone")
  end

  def test_create_passes_caller_key_and_rejects_bad_keys_before_io
    server = receipts_server(200, { result: R::CreateResult::OK, receipt: REF })
    client = client_for(server)
    client.receipts.create(**sample_create, idempotency_key: "order-1:v1")
    assert_equal "order-1:v1", receipt_calls(server).first.headers["idempotency-key"]
    ["bad key", "k" * 129].each do |key|
      error = assert_raises(LinkConsole::ValidationError) { client.receipts.create(**sample_create, idempotency_key: key) }
      assert_equal "invalid Idempotency-Key", error.message
    end
    client.receipts.create(**sample_create, idempotency_key: "k" * 128)
    assert_equal 2, receipt_calls(server).length
  end

  def test_external_id_key_matches_shared_vector
    assert_equal "ext-3bf8b157c4238eefe5ae4a66eca81c6b887d4dce", LinkConsole::Idempotency.from_external_id("order-42")
  end

  def test_create_without_key_or_external_id_fails_locally
    server = receipts_server(200, { result: R::CreateResult::OK, receipt: REF })
    client = client_for(server)
    params = sample_create.except(:external_id)
    error = assert_raises(LinkConsole::ValidationError) { client.receipts.create(**params) }
    assert_includes error.message, "external_id"
    assert_includes error.message, "idempotency_key"
    assert_empty receipt_calls(server)
    client.receipts.create(**params, idempotency_key: "caller-key")
    assert_equal "caller-key", receipt_calls(server).first.headers["idempotency-key"]
  end

  def test_unknown_kind_in_response_is_kept
    server = receipts_server(200, { result: R::CreateResult::OK, receipt: REF.merge("kind" => "RECEIPT_KIND_FUTURE") })
    ref = client_for(server).receipts.create(**sample_create)
    assert_equal "RECEIPT_KIND_FUTURE", ref.kind
  end

  def test_create_validation_before_io
    server = receipts_server(200, {})
    client = client_for(server)
    [{ kind: nil }, { kind: "" }, { kind: R::Kind::UNSPECIFIED },
     { miniapp_subject: R::MiniappSubject.new(app_id: "a", sub: "s") }, { delivery_fee: 1.5 },
     { lines: [{ name: "Tea", qty: "2", unit_price: 1, amount: 1 }] }, { total: "10" },
     { due_at: "tomorrow" }].each do |change|
      assert_raises(LinkConsole::ValidationError, change.inspect) { client.receipts.create(**sample_create, **change) }
    end
    assert_empty receipt_calls(server)
  end

  # Regression: Rational and Complex qty were sent as JSON strings ("1/3").
  def test_qty_is_always_a_json_number
    server = receipts_server(200, { result: R::CreateResult::OK, receipt: REF })
    client = client_for(server)
    line = { name: "Tea", unit_price: 1, amount: 1 }
    [[Rational(1, 3), 1 / 3.0], [Rational(4, 2), 2.0], [2, 2], [2.5, 2.5]].each do |qty, expected|
      client.receipts.create(kind: R::Kind::SALE, phone: "+15555550100", currency: "USD", locale: "en-US",
                             lines: [line.merge(qty: qty)], idempotency_key: "q-1")
      raw = receipt_calls(server).last.body
      sent = JSON.parse(raw)["lines"].first["qty"]
      assert_kind_of Numeric, sent, raw
      assert_equal expected, sent
    end
  end

  def test_qty_rejects_non_real_and_non_finite_before_io
    server = receipts_server(200, {})
    client = client_for(server)
    [Complex(2, 0), Complex(1, 1), Float::NAN, Float::INFINITY, -Float::INFINITY, 10**400, Rational(10**400, 1),
     "2", nil].each do |qty|
      assert_raises(LinkConsole::ValidationError, qty.inspect) do
        client.receipts.create(kind: R::Kind::SALE, phone: "+15555550100", currency: "USD", locale: "en-US",
                               lines: [{ name: "Tea", qty: qty, unit_price: 1, amount: 1 }])
      end
    end
    assert_empty receipt_calls(server)
  end

  def test_create_maps_recipient_not_found
    server = receipts_server(404, { result: R::CreateResult::RECIPIENT_NOT_FOUND })
    error = assert_raises(LinkConsole::RecipientNotFoundError) { client_for(server).receipts.create(**sample_create) }
    assert_kind_of LinkConsole::ReceiptResultError, error
    assert_kind_of LinkConsole::APIError, error
    assert_equal ["CREATE_RECEIPT_RESULT_CODE_RECIPIENT_NOT_FOUND", "RECIPIENT_NOT_FOUND", 404],
                 [error.result, error.short_code, error.status_code]
    refute_kind_of LinkConsole::ReceiptIdempotencyConflictError, error
    assert_nil error.receipt
  end

  def test_create_maps_every_refusal
    {
      "IDEMPOTENCY_CONFLICT" => [409, LinkConsole::ReceiptIdempotencyConflictError],
      "RECIPIENT_NOT_FOUND" => [404, LinkConsole::RecipientNotFoundError],
      "RECIPIENT_LIMIT" => [429, LinkConsole::RecipientLimitError],
      "MERCHANT_NOT_ENABLED" => [403, LinkConsole::MerchantNotEnabledError],
      "PHONE_SEND_NOT_ALLOWED" => [403, LinkConsole::PhoneSendNotAllowedError],
      "MINIAPP_NOT_IN_PROJECT" => [403, LinkConsole::MiniappNotInProjectError],
      "INVALID_TOTALS" => [422, LinkConsole::InvalidTotalsError],
      "REF_NOT_FOUND" => [422, LinkConsole::RefNotFoundError],
      "REFUND_EXCEEDS_TOTAL" => [422, LinkConsole::RefundExceedsTotalError],
      "SENDER_NOT_READY" => [503, LinkConsole::SenderNotReadyError]
    }.each do |code, (status, klass)|
      server = receipts_server(status, { result: "CREATE_RECEIPT_RESULT_CODE_#{code}" })
      error = assert_raises(klass, code) { client_for(server).receipts.create(**sample_create) }
      assert_instance_of klass, error
      assert_equal [code, status], [error.code, error.status_code]
    end
  end

  # A refusal is final even with a retryable status: exactly one request.
  def test_refusals_are_never_retried
    { R::CreateResult::RECIPIENT_LIMIT => [429, LinkConsole::RecipientLimitError],
      R::CreateResult::SENDER_NOT_READY => [503, LinkConsole::SenderNotReadyError] }.each do |result, (status, klass)|
      server = receipts_server(status, { result: result })
      error = assert_raises(klass) { client_for(server, retry_config: fast_retries).receipts.create(**sample_create) }
      assert_equal [status, 1], [error.status_code, receipt_calls(server).length], result
    end
  end

  def test_gateway_errors_without_result_retried_with_same_key
    server = receipts_server(503, { code: "ERROR_CODE_UNAVAILABLE",
                                    detail: "receipts dependency unavailable; retry the same request" })
    error = assert_raises(LinkConsole::APIError) do
      client_for(server, retry_config: fast_retries).receipts.create(**sample_create)
    end
    assert_equal [LinkConsole::APIError, 503, "ERROR_CODE_UNAVAILABLE"], [error.class, error.status_code, error.code]
    calls = receipt_calls(server)
    assert_equal [3, [LinkConsole::Idempotency.from_external_id("order-1")], 1],
                 [calls.length, calls.map { |c| c.headers["idempotency-key"] }.uniq, calls.map(&:body).uniq.length]
  end

  def test_create_requires_currency_and_locale_before_io
    server = receipts_server(200, { result: R::CreateResult::OK, receipt: REF })
    client = client_for(server)
    currency = "currency is required: an ISO 4217 code in upper case, such as USD"
    locale = "locale is required: a BCP 47 language tag, such as en-US"
    too_long = "en-#{(['abcdefgh'] * 4).join('-')}"
    [[{ currency: "" }, currency], [{ currency: "usd" }, currency], [{ currency: nil }, currency],
     [{ currency: "USDT" }, currency], [{ locale: "" }, locale], [{ locale: "en_US" }, locale],
     [{ locale: nil }, locale], [{ locale: too_long }, locale]].each do |change, message|
      error = assert_raises(LinkConsole::ValidationError, change.inspect) { client.receipts.create(**sample_create, **change) }
      assert_equal message, error.message
    end
    assert_empty receipt_calls(server)
    client.receipts.create(**sample_create, locale: "zh-Hant-TW")
    assert_equal "zh-Hant-TW", receipt_calls(server).first.json["locale"]
  end

  def test_unknown_result_is_base_refusal_and_plain_errors_stay
    server = receipts_server(422, { result: "CREATE_RECEIPT_RESULT_CODE_SOMETHING_NEW" })
    error = assert_raises(LinkConsole::ReceiptResultError) { client_for(server).receipts.create(**sample_create) }
    assert_instance_of LinkConsole::ReceiptResultError, error
    assert_equal "SOMETHING_NEW", error.code

    server = receipts_server(401, { code: "ERROR_CODE_UNAUTHENTICATED", detail: "bad token" })
    assert_raises(LinkConsole::AuthenticationError) { client_for(server).receipts.create(**sample_create) }
    server = receipts_server(500, "oops")
    error = assert_raises(LinkConsole::APIError) { client_for(server).receipts.create(**sample_create) }
    refute_kind_of LinkConsole::ReceiptResultError, error
  end

  def test_unexpected_success_result_is_invalid_response
    [{ result: R::CreateResult::OK }, { result: R::MarkPaidResult::OK, receipt: REF },
     { result: R::CreateResult::OK, receipt: REF.merge("id" => "") }].each do |body|
      server = receipts_server(200, body)
      assert_raises(LinkConsole::InvalidResponseError) { client_for(server).receipts.create(**sample_create) }
    end
  end

  def test_mark_invoice_paid_invoice_closed_is_typed
    server = receipts_server(409, { result: R::MarkPaidResult::INVOICE_CLOSED, receipt: REF })
    error = assert_raises(LinkConsole::InvoiceClosedError) do
      client_for(server).receipts.mark_invoice_paid(
        external_id: "inv-1", payment: { method: R::PaymentMethod::CARD_ONLINE, label: "Visa 4242" },
        paid_at: "2026-12-02T08:00:00+05:00"
      )
    end
    assert_equal RECEIPT_ID, error.receipt.id
    call = receipt_calls(server).first
    assert_equal "/sdk/v1/receipts/invoices/mark-paid", call.path
    assert_equal "paid-#{LinkConsole::Idempotency.from_external_id('inv-1')}", call.headers["idempotency-key"]
    assert_equal({ "external_id" => "inv-1",
                   "payment" => { "method" => "PAYMENT_METHOD_CARD_ONLINE", "label" => "Visa 4242" },
                   "paid_at" => "2026-12-02T08:00:00+05:00" }, call.json)
  end

  def test_mark_invoice_paid_success
    server = receipts_server(200, { result: R::MarkPaidResult::OK, receipt: REF })
    ref = client_for(server).receipts.mark_invoice_paid(receipt_id: RECEIPT_ID)
    assert_equal RECEIPT_ID, ref.id
    assert_equal({ "receipt_id" => RECEIPT_ID }, receipt_calls(server).first.json)
    assert_equal "paid-#{RECEIPT_ID}", receipt_calls(server).first.headers["idempotency-key"]
  end

  def test_cancel_invoice_maps_not_invoice_and_not_found
    server = receipts_server(422, { result: R::CancelResult::NOT_INVOICE })
    assert_raises(LinkConsole::NotInvoiceError) do
      client_for(server).receipts.cancel_invoice(receipt_id: RECEIPT_ID, reason: "duplicate")
    end
    call = receipt_calls(server).first
    assert_equal "/sdk/v1/receipts/invoices/cancel", call.path
    assert_equal "cancel-#{RECEIPT_ID}", call.headers["idempotency-key"]
    assert_equal({ "receipt_id" => RECEIPT_ID, "reason" => "duplicate" }, call.json)

    server = receipts_server(404, { result: R::CancelResult::NOT_FOUND })
    assert_raises(LinkConsole::ReceiptNotFoundError) { client_for(server).receipts.cancel_invoice(external_id: "x") }
    server = receipts_server(200, { result: R::CancelResult::OK, receipt: REF })
    assert_equal RECEIPT_ID, client_for(server).receipts.cancel_invoice(external_id: "x").id
  end

  def test_mark_paid_and_cancel_require_exactly_one_ref
    server = receipts_server(200, {})
    client = client_for(server)
    [{}, { receipt_id: "a", external_id: "b" }, { receipt_id: "" }].each do |args|
      assert_raises(LinkConsole::ValidationError) { client.receipts.mark_invoice_paid(**args) }
      assert_raises(LinkConsole::ValidationError) { client.receipts.cancel_invoice(**args) }
    end
    assert_raises(LinkConsole::ValidationError) { client.receipts.get(" ") }
    assert_raises(LinkConsole::ValidationError) { client.receipts.get_by_external_id(nil) }
    assert_empty receipt_calls(server)
  end

  def test_get_parses_lines_string_money_and_delivery_error
    server = receipts_server(200, { receipt: {
                               "id" => RECEIPT_ID, "external_id" => "order-1", "number" => "A-1",
                               "kind" => "RECEIPT_KIND_INVOICE", "state" => "awaiting", "revision" => 3,
                               "delivery_status" => "failed", "delivery_error" => "PRICE_NOT_SET", "verify_url" => "",
                               "issued_at" => "2026-12-01T10:00:00Z", "currency" => "USD",
                               "total" => "9007199254740993", "refunded_total" => "250",
                               "due_at" => "2026-12-31T00:00:00Z",
                               "lines" => [{ "name" => "Tea", "pack" => "100 g", "qty" => 2.5, "unit_price" => "500",
                                             "amount" => "1250" }]
                             } })
    receipt = client_for(server, retry_config: fast_retries).receipts.get(RECEIPT_ID)
    call = receipt_calls(server).first
    assert_equal ["/sdk/v1/receipts/get", nil, { "receipt_id" => RECEIPT_ID }],
                 [call.path, call.headers["idempotency-key"], call.json]
    assert_equal [9_007_199_254_740_993, 250, "failed", "PRICE_NOT_SET", R::Kind::INVOICE, "USD", 3],
                 [receipt.total, receipt.refunded_total, receipt.delivery_status, receipt.delivery_error, receipt.kind,
                  receipt.currency, receipt.revision]
    assert_equal Time.utc(2026, 12, 31), receipt.due_at
    assert_nil receipt.paid_at
    line = receipt.lines.first
    assert_equal [1, 2.5, 500, 1250, "100 g"], [receipt.lines.length, line.qty, line.unit_price, line.amount, line.pack]
  end

  def test_get_by_external_id_uses_path_and_no_key
    server = receipts_server(200, { receipt: { "id" => RECEIPT_ID, "external_id" => "order-1",
                                               "kind" => "RECEIPT_KIND_SALE", "total" => "10" } })
    receipt = client_for(server).receipts.get_by_external_id("order-1")
    assert_equal ["order-1", 10, 0, []], [receipt.external_id, receipt.total, receipt.refunded_total, receipt.lines]
    call = receipt_calls(server).first
    assert_equal ["/sdk/v1/receipts/by-external-id", nil, { "external_id" => "order-1" }],
                 [call.path, call.headers["idempotency-key"], call.json]
  end

  def test_reads_unknown_id_and_invalid_receipt
    server = receipts_server(404, { code: "ERROR_CODE_NOT_FOUND", detail: "receipt not found" })
    error = assert_raises(LinkConsole::APIError) { client_for(server).receipts.get(RECEIPT_ID) }
    assert_equal [404, "ERROR_CODE_NOT_FOUND"], [error.status_code, error.code]
    refute_kind_of LinkConsole::ReceiptResultError, error
    [{}, { receipt: { id: "" } }, { receipt: { id: RECEIPT_ID, total: 10.5 } },
     { receipt: { id: RECEIPT_ID, lines: {} } }].each do |body|
      server = receipts_server(200, body)
      assert_raises(LinkConsole::InvalidResponseError, body.inspect) { client_for(server).receipts.get(RECEIPT_ID) }
    end
  end
end
