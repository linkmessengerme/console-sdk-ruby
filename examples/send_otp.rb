# frozen_string_literal: true

# Sends a one-time code. Run from the repository root:
#
#   LINK_KEY_FILE=link-oauth-client.json LINK_PHONE=+15555550100 ruby -Ilib examples/send_otp.rb
#
# The key-file is the JSON you download from Link Console when you create an
# OAuth client. Never commit it.
require "link_console_sdk"

def required(name)
  value = ENV.fetch(name, "").strip
  abort "set #{name} before running" if value.empty?
  value
end

client = LinkConsole::Client.from_file(required("LINK_KEY_FILE"), timeout: 10)

begin
  response = client.otp.send_code(
    phone: required("LINK_PHONE"),
    code: format("%06d", rand(1_000_000)),
    locale: LinkConsole::OTP::Locale::ENGLISH, # optional; detected from the phone when omitted
    # A stable business key makes retries outside this process safe.
    idempotency_key: "signup:user-123:attempt-1"
  )
  puts "request_id=#{response.request_id} status=#{response.status}"
rescue LinkConsole::RateLimitError => e
  abort "rate limited, retry after #{e.retry_after || 'a while'}"
rescue LinkConsole::AuthenticationError => e
  abort "credentials rejected: #{e.message}"
rescue LinkConsole::Error => e
  abort e.message
end
