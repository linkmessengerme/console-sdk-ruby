# frozen_string_literal: true

# Issues an invoice, then marks it paid. Run from the repository root:
#
#   LINK_KEY_FILE=link-oauth-client.json ruby -Ilib examples/receipts_invoice.rb
#
# An invoice is a receipt the user pays later. Close it with mark_invoice_paid
# once the money arrives, or with cancel_invoice. LINK_API_BASE_URL optionally
# overrides the API URL.
require "link_console_sdk"

def required(name)
  value = ENV.fetch(name, "").strip
  abort "set #{name} before running" if value.empty?
  value
end

client = LinkConsole::Client.from_file(required("LINK_KEY_FILE"), base_url: ENV.fetch("LINK_API_BASE_URL", nil))
receipts = LinkConsole::Receipts

invoice = client.receipts.create(
  external_id: "invoice-1001",
  kind: receipts::Kind::INVOICE,
  phone: "+15555550100",
  currency: "USD",
  locale: "en-US",
  lines: [receipts::Line.new(name: "Monthly plan", qty: 1, unit_price: 1500, amount: 1500)],
  due_at: Time.now + (3 * 24 * 60 * 60)
)
puts "invoice #{invoice.id} state=#{invoice.state}"

# Later, when the payment arrives. Marking it paid again is safe.
begin
  paid = client.receipts.mark_invoice_paid(
    external_id: "invoice-1001",
    payment: receipts::PaymentInfo.new(payment_method: receipts::PaymentMethod::CARD_ONLINE, label: "Visa 4242")
  )
rescue LinkConsole::InvoiceClosedError
  abort "the invoice was cancelled"
end
puts "invoice #{paid.id} state=#{paid.state}"

# Or, to withdraw it instead:
#   client.receipts.cancel_invoice(external_id: "invoice-1001", reason: "Order changed")
