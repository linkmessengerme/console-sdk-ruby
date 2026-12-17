# frozen_string_literal: true

# Test-only merchant lifecycle: create, read, look up and cancel an order. It
# does not run native checkout or grant goods. Persist the operation UUIDs and
# the entire request in your backend before the first call, and reuse them
# unchanged when rerunning after a lost response.
#
#   LINK_TEST_KEY_FILE=test-key.json LINK_APP_ID=... LINK_VERIFIED_BUYER_SUB=... \
#   LINK_MERCHANT_ORDER_ID=order-1 LINK_PAYMENT_CURRENCY=... LINK_PAYMENT_METHOD=... \
#   LINK_CREATE_OPERATION_ID=<uuid> LINK_CANCEL_OPERATION_ID=<uuid> ruby -Ilib examples/miniapp_payments.rb
require "link_console_sdk"

def required(name)
  value = ENV.fetch(name, "").strip
  abort "set #{name} before running" if value.empty?
  value
end

client = LinkConsole::Client.from_file(required("LINK_TEST_KEY_FILE"))
abort "this example requires Test credentials" unless client.credentials_info.environment == "test"

payments = LinkConsole::Payments
app_id = required("LINK_APP_ID")
create_operation_id = required("LINK_CREATE_OPERATION_ID")
cancel_operation_id = required("LINK_CANCEL_OPERATION_ID")
abort "use distinct persisted UUIDs for create and cancel" if create_operation_id == cancel_operation_id
merchant_order_id = required("LINK_MERCHANT_ORDER_ID")

created = client.payments.create_order(
  app_id: app_id,
  operation_id: create_operation_id,
  merchant_order_id: merchant_order_id,
  # From an authenticated, verified Mini App backend session, never an
  # arbitrary buyer identity supplied by Mini App JavaScript.
  buyer_sub: required("LINK_VERIFIED_BUYER_SUB"),
  product: payments::ProductSnapshot.new(sku: "coins-100", version: 1, name: "100 coins",
                                         kind: payments::ProductKind::CONSUMABLE),
  payment: payments::PaymentTerms.new(amount_minor: 1250, currency: required("LINK_PAYMENT_CURRENCY"),
                                      payment_method: required("LINK_PAYMENT_METHOD")),
  test_outcome: payments::TestOutcome::SUCCESS
)
abort "business result: #{created.result}" unless created.result == payments::CreateOrderResult::OK

order_id = created.checkout.order.order_id
current = client.payments.get_order(app_id: app_id, order_id: order_id)
found = client.payments.get_order_by_merchant_reference(app_id: app_id, merchant_order_id: merchant_order_id)
abort "merchant reference mismatch" unless found.order.order_id == order_id

cancelled = client.payments.cancel_order(app_id: app_id, order_id: order_id, operation_id: cancel_operation_id)
puts "order=#{order_id} status=#{current.order.status} cancel_result=#{cancelled.result}"
# record_fulfillment is shown in README.md. Call it only after PAID and an
# idempotent item grant plus a durable receipt committed in your own database.
