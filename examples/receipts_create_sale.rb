# frozen_string_literal: true

# Sends a sale receipt to a Link user and reads it back. Run from the repository root:
#
#   LINK_KEY_FILE=link-oauth-client.json ruby -Ilib examples/receipts_create_sale.rb
#
# Receipts are in beta: they work once Link enables them for your project.
# Use a Test key-file while you integrate. LINK_API_BASE_URL optionally
# overrides the API URL, for example for a local mock server.
require "link_console_sdk"

def required(name)
  value = ENV.fetch(name, "").strip
  abort "set #{name} before running" if value.empty?
  value
end

client = LinkConsole::Client.from_file(required("LINK_KEY_FILE"), base_url: ENV.fetch("LINK_API_BASE_URL", nil))
receipts = LinkConsole::Receipts

# Amounts are Integer minor units (cents for USD). The idempotency key is derived
# from external_id, so repeating this call after a timeout never issues a second receipt.
begin
  ref = client.receipts.create(
    external_id: "order-42",
    kind: receipts::Kind::SALE,
    phone: "+15555550100", # or miniapp_subject: { app_id: "...", sub: "..." } for a user of your Mini App
    currency: "USD",
    locale: "en-US",
    lines: [receipts::Line.new(name: "Green tea", pack: "100 g", qty: 2, unit_price: 450, amount: 900)],
    delivery_fee: 300,
    payment: receipts::PaymentInfo.new(payment_method: receipts::PaymentMethod::CARD_ONLINE, label: "Visa 4242")
  )
rescue LinkConsole::RecipientNotFoundError
  abort "this phone number has no Link account"
rescue LinkConsole::RecipientLimitError, LinkConsole::SenderNotReadyError
  abort "not sent; try again later with the same external_id"
end
puts "receipt #{ref.id} number=#{ref.number} delivery=#{ref.delivery_status}"

# Delivery is asynchronous; read the receipt later (or subscribe to receipt webhooks).
current = client.receipts.get_by_external_id("order-42")
puts "total=#{current.total} #{current.currency} delivery=#{current.delivery_status}"
