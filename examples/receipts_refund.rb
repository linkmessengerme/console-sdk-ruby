# frozen_string_literal: true

# Refunds part of an issued receipt. Run from the repository root:
#
#   LINK_KEY_FILE=link-oauth-client.json LINK_RECEIPT_ID=<receipt id> ruby -Ilib examples/receipts_refund.rb
#
# The refund goes to the recipient of the original receipt. LINK_API_BASE_URL
# optionally overrides the API URL.
require "link_console_sdk"

def required(name)
  value = ENV.fetch(name, "").strip
  abort "set #{name} before running" if value.empty?
  value
end

client = LinkConsole::Client.from_file(required("LINK_KEY_FILE"), base_url: ENV.fetch("LINK_API_BASE_URL", nil))
sale_id = required("LINK_RECEIPT_ID")
receipts = LinkConsole::Receipts

# No phone or Mini App user here: a refund always goes to the original recipient.
begin
  ref = client.receipts.create(
    external_id: "order-42-refund-1",
    kind: receipts::Kind::REFUND,
    ref_receipt_id: sale_id,
    currency: "USD",
    locale: "en-US",
    lines: [receipts::Line.new(name: "Green tea", pack: "100 g", qty: 1, unit_price: 450, amount: 450)],
    purpose: "Item out of stock"
  )
rescue LinkConsole::RefundExceedsTotalError
  abort "the refunds would exceed the original total"
rescue LinkConsole::RefNotFoundError
  abort "no such receipt to refund"
end
# An APIError with HTTP 409 and no result code means the receipt has reached its
# refund limit and cannot be changed any more.
puts "refund #{ref.id} number=#{ref.number}"
