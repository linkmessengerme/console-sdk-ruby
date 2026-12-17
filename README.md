# Link Console Ruby SDK

Official Ruby server SDK for Link Console APIs: OTP delivery, Login with Link,
Mini Apps UserInfo, Mini Apps merchant payments and online receipts.

The SDK authenticates with OAuth2 `client_credentials` using a `private_key_jwt`
client assertion (Ed25519), mints and caches short-lived access tokens per
scope, sends idempotency keys, normalizes OTP phone numbers and maps API
failures to typed Ruby exceptions. It has **no runtime dependencies**: only
the standard library (`net/http`, `json`, `openssl`, `securerandom`).

Requires Ruby 3.1 or newer.

## Install

```ruby
# Gemfile
gem "link_console_sdk"
```

```sh
bundle install
# or
gem install link_console_sdk
```

## Quickstart

```ruby
require "link_console_sdk"

client = LinkConsole::Client.from_file("link-oauth-client.json")

response = client.otp.send_code(
  phone: "+85251234567",
  code: "123456",
  locale: LinkConsole::OTP::Locale::ENGLISH, # optional; detected from the phone when omitted
  idempotency_key: "signup:user-123:attempt-1"
)
puts "request_id=#{response.request_id} status=#{response.status}"
```

Create one client at startup and reuse it: it is thread-safe and keeps the
token caches.

## Credentials file

When you create (or rotate) an OAuth client in Link Console, you download a
JSON key-file:

```json
{
  "type": "link_oauth_client",
  "client_id": "your-client-id",
  "private_key": "-----BEGIN PRIVATE KEY-----\n...\n-----END PRIVATE KEY-----",
  "token_url": "https://api.example.com/oauth/v1/token",
  "api_base_url": "https://api.example.com",
  "issuer": "https://api.example.com",
  "environment": "live",
  "project_id": "my-project-a1b2c3"
}
```

- `private_key` is a PKCS#8 Ed25519 private key in PEM form. It is issued once;
  Console keeps only the public key. Treat it like a password and never commit
  the file.
- `token_url` and `issuer` are optional: they default to
  `<api_base_url>/oauth/v1/token` and `api_base_url`.
- The SDK never logs, inspects or prints `private_key`; errors never contain it.

Other constructors:

```ruby
# Key-file contents (for example from a secret manager):
client = LinkConsole::Client.from_json(ENV.fetch("LINK_KEY_JSON"))

# Programmatic: client_id + PEM private key + API base URL.
client = LinkConsole::Client.new(
  client_id: "your-client-id",
  private_key: ENV.fetch("LINK_PRIVATE_KEY"),
  base_url: "https://api.example.com"
)

# base_url: on from_file/from_json replaces api_base_url and token_url; the issuer is kept.
client = LinkConsole::Client.from_file("link-oauth-client.json", base_url: "https://regional.example.com")

client.credentials_info
# => #<struct LinkConsole::CredentialsInfo type="link_oauth_client", client_id="...",
#      project_id="...", environment="live", api_base_url="https://api.example.com">
```

### Authentication flow

On the first call for a scope (and whenever the cached token is near expiry, or
after a `401`), the SDK signs a short-lived client assertion with your Ed25519
key, exchanges it at `token_url` for an app access token and caches it until 30
seconds before it expires. The private key stays on your backend, so a fresh
token can be minted at any time; there is no refresh token.

Each product has its own lazily minted token: OTP requests `scope=otp`, payments
`scope=payments`, receipts `scope=receipts`. Enabling one API does not require
the other scopes.

## OTP

```ruby
response = client.otp.send_code(
  phone: "85251234567",            # sent as "+85251234567"
  code: "123456",                  # 4-10 latin letters or digits
  locale: "en",                    # optional: ru, en, kk, uz (LinkConsole::OTP::Locale)
  template_id: "tpl_a1b2c3d4",     # optional; project default otherwise
  variables: { "name" => "Test User" }, # optional template substitutions; {{code}} is automatic
  idempotency_key: "signup:user-123:attempt-1"
)
response.request_id    # => "req_..."
response.phone         # => "+85251234567"
response.status        # => "queued"
response.template_used # => template id, "fallback" or nil
response.locale_used   # => "en" or nil
```

The method is named `send_code` (not `send`) so it does not shadow Ruby's
`Object#send`. Phones are trimmed and accepted with or without `+` (8-15
digits); invalid input raises `LinkConsole::ValidationError` before any request.

## Login and Mini Apps UserInfo

Read fresh profile data with a **user access token** supplied per call:

```ruby
# Login: access token from the user's completed Login authorization flow.
info = client.login.get_user_info(login_access_token, expected_subject: verified_session_sub)
info.sub
info.name                  # nil unless authorized
info.preferred_username
info.picture
info.phone_number          # nil when not authorized; do not log it
info.phone_number_verified # nil whenever phone_number is nil

# Mini Apps: the ma_ token returned by LinkMiniApp.init().
mini = client.mini_apps.get_user_info(mini_app_token, expected_subject: verified_mini_app_sub)
mini.profile&.name
mini.profile&.username
mini.profile&.avatar_url
mini.phone_number
```

UserInfo uses only the supplied bearer: no app token, no retries, no redirects,
no cookies and no caching. The API origin must be HTTPS (HTTP only on
`localhost`, `127.0.0.1` or `::1`) with no path prefix, query, credentials or
fragment, otherwise `LinkConsole::ConfigError` is raised before any request.
Responses must be `application/json`, at most 64 KiB and valid UTF-8; a malformed
response or a subject mismatch raises `LinkConsole::InvalidResponseError`. A
rejected token raises `LinkConsole::AuthenticationError` (401 `INVALID_TOKEN`,
403 `INSUFFICIENT_SCOPE`); 429 raises `LinkConsole::RateLimitError`. Errors never
include the response body or the token.

`expected_subject` binds the response to the `sub` of a session you already
verified. Get a fresh Login access token through your authorization flow after
expiry; Mini App tokens last 60 seconds and the frontend obtains the current one
from `init()`.

## Verify a Login ID token on your backend

`LoginClient` needs no private key, only public configuration:

```ruby
# Reuse one LoginClient; configure only your backend's public Login client IDs.
login = LinkConsole::LoginClient.new(
  issuer: "https://api-sdk.linkmessenger.me",
  api_base_url: "https://api-sdk-fr.linkmessenger.me", # optional regional origin
  client_ids: ["YOUR_IOS_LOGIN_CLIENT_ID", "YOUR_ANDROID_LOGIN_CLIENT_ID"]
)

# saved_challenge was created by YOUR backend before sign-in and is consumed once.
identity = login.verify_id_token(id_token, saved_challenge.nonce)
profile = login.get_user_info(login_access_token, expected_subject: identity.subject)
# Map (identity.issuer, identity.subject) to your account, check profile.phone_number
# if your application requires a phone, then issue your own session tokens.

case identity.device_trust
when LinkConsole::DeviceTrust::VERIFIED then :genuine_app_on_genuine_device
when LinkConsole::DeviceTrust::UNLOCKED then :hardware_key_unlocked_bootloader # Android only
when LinkConsole::DeviceTrust::MISMATCH then :attestation_of_another_app
when LinkConsole::DeviceTrust::NONE then :nothing_known
when "" then :device_attestation_off
end
```

`verify_id_token` checks the header (`alg` EdDSA, `typ` JWT, `kid`, no `crit`,
`jku`, `jwk`, `x5u`, `x5c`, `b64`), the configured issuer, exactly one allowed
audience with a matching `azp`, the subject, `iat`/`exp`/optional `nbf` with
30 seconds of clock tolerance, the expected nonce (constant-time) and rejects
access tokens (`token_use`). These claim checks run **before** any network
request. It then verifies the Ed25519 signature with the key for `kid` and
returns `LinkConsole::IdTokenClaims` with `issuer`, `subject`, `client_id`,
`nonce`, `issued_at`, `expires_at` (`Time`) and `device_trust`.

`device_trust` is informational: a missing or malformed claim is `""` and never
rejects a token; an unknown well-formed level is passed through unchanged.

Signing keys come only from `<api_base_url>/.well-known/openid-configuration`
and `<api_base_url>/oauth/v1/jwks.json` (validated issuer, URL, algorithms and
key shape). Keys are cached for five minutes; an unknown `kid` refetches at most
every 30 seconds; a failed load can be retried after one second; concurrent
loads are coalesced. The HTTP timeout is capped at five seconds.

Errors: `LinkConsole::InvalidIdTokenError` (rejected token),
`LinkConsole::LoginKeySourceError` (discovery or keys unavailable or untrusted),
`LinkConsole::InvalidLoginConfigError` (invalid trusted configuration; a
`ConfigError`).

Generate the nonce on your backend with `SecureRandom.urlsafe_base64(32)`, store
it in a short-lived one-use challenge and pass it to native sign-in. The nonce
must be 32-256 base64url characters and must come from your saved state, never
from the incoming token. `verify_id_token` compares it; your backend must
consume the challenge atomically.

## Mini Apps merchant payments

```ruby
P = LinkConsole::Payments

# client is created from a Test key file. IDs and buyer_sub come from saved backend state.
created = client.payments.create_order(
  app_id: app_id,
  operation_id: saved_create_operation_id, # persisted lowercase UUID
  merchant_order_id: merchant_order_id,
  buyer_sub: verified_buyer_sub,
  product: P::ProductSnapshot.new(sku: "coins-100", version: 1, name: "100 coins",
                                  kind: P::ProductKind::CONSUMABLE),
  # currency and payment method: the values your Mini App is enabled for in Link Console.
  payment: P::PaymentTerms.new(amount_minor: 1250, currency: currency, payment_method: enabled_method),
  test_outcome: P::TestOutcome::SUCCESS # Test only; omit for Live
)
unless created.result == P::CreateOrderResult::OK
  # A business refusal: checkout can be nil.
  raise "create result: #{created.result}"
end

order_id = created.checkout.order.order_id
current = client.payments.get_order(app_id: app_id, order_id: order_id)
found = client.payments.get_order_by_merchant_reference(app_id: app_id, merchant_order_id: merchant_order_id)
cancelled = client.payments.cancel_order(app_id: app_id, order_id: order_id,
                                         operation_id: saved_cancel_operation_id)

# Only after a PAID order and your durable grant/receipt transaction has committed:
ack = client.payments.record_fulfillment(
  app_id: app_id, order_id: paid_order.order_id, operation_id: saved_fulfillment_operation_id,
  receipt_id: committed_receipt_id, sku: paid_order.product.sku,
  product_version: paid_order.product.version, buyer_sub: paid_order.buyer_sub
)
raise "fulfillment result: #{ack.result}" unless ack.result == P::RecordFulfillmentResult::OK
```

`product:` and `payment:` also accept Hashes (`{ amount_minor: 1250, currency: "...", method: "..." }`).
The wire field `method` is exposed as `payment_method` on the Ruby structs so it
does not shadow `Object#method`.

| Operation | Path after `/sdk/v1/miniapps/payments/orders` |
| --- | --- |
| `create_order` | empty suffix |
| `get_order` | `/get` |
| `get_order_by_merchant_reference` | `/by-merchant-reference` |
| `cancel_order` | `/cancel` |
| `record_fulfillment` | `/fulfillment` |

All five are POST with the gateway's ProtoJSON contract (snake_case fields, full
enum names). Int64 values (amounts, versions, revisions) are Ruby Integers,
sent and parsed as decimal strings, lossless up to 9223372036854775807.
Timestamps are `Time` in UTC with nanoseconds kept; an absent `paid_at` is nil.
Unknown enum strings are returned as is.

Persist the complete mutation request **before** sending it, including a
nonzero lowercase UUID `operation_id`, and reuse the same UUID and identical body
after timeouts, lost responses or restarts. Payments use body-level idempotency,
not the `Idempotency-Key` header. Reads and validated mutations use the retry
policy; a 401 refreshes only the payments token. Invalid mutations raise
`ValidationError` ("invalid payment request") before any request.

HTTP 200 means the request was processed, not that the purchase succeeded:
inspect `result`. Create can return access-not-approved/revoked,
method-not-available or idempotency-conflict; cancel can return order-expired,
already-paid, attempt-in-progress, cancelled or idempotency-conflict;
fulfillment can return fulfillment-conflict or idempotency-conflict. Business
results are never raised or retried. Non-2xx ProtoJSON errors use the usual
error classes and keep `ERROR_CODE_*`, `request_id` and `details` (`trace_id`,
`field_violations`, `rate_limit`).

The backend obtains `buyer_sub` from its verified Mini App session and computes
the product snapshot and price itself; never trust values from Mini App
JavaScript. Mini App payment access is a separate per-app Test/Live grant. Native
checkout belongs to the Link host. Poll the order for authoritative state;
cancellation is not a refund. After observing `PAID`, commit your item grant and
durable receipt idempotently in your database, then record it with
`record_fulfillment`, which does not grant the item itself.

## Online receipts

**Beta.** Receipts work once Link enables them for your project; until then every call is
refused with `MerchantNotEnabledError`. Test credentials issue test receipts, which have no public check page.
Sending by phone needs a separate permission (`PhoneSendNotAllowedError`); a receipt sent by phone waits in
`awaiting_consent` until the buyer allows receipts from you. Delivery is asynchronous:
the delivery status goes through `pending`, `awaiting_consent`, `queued`, `sent`, `delivered`,
`read` or `failed`.

Use `client.receipts`; it lazily requests **only `scope=receipts`** with its own token cache.

```ruby
R = LinkConsole::Receipts

begin
  ref = client.receipts.create(
    external_id: "order-42",
    kind: R::Kind::SALE,
    phone: "+15555550100", # or miniapp_subject: { app_id: app_id, sub: verified_sub }
    currency: "USD",
    locale: "en-US",
    lines: [R::Line.new(name: "Green tea", qty: 2, unit_price: 450, amount: 900)]
  ) # the idempotency key is derived from external_id (or pass idempotency_key:)
rescue LinkConsole::RecipientNotFoundError
  # the recipient is not a Link user
end

receipt = client.receipts.get(ref.id)
receipt = client.receipts.get_by_external_id("order-42")
receipt.total          # Integer minor units
receipt.delivery_status
receipt.delivery_error # e.g. "PRICE_NOT_SET", "" otherwise

client.receipts.mark_invoice_paid(external_id: "inv-1", paid_at: Time.now)
client.receipts.cancel_invoice(receipt_id: invoice_id, reason: "duplicate")
```

Set exactly one of `phone` (only for merchants allowed to send by phone) or
`miniapp_subject` for SALE and INVOICE; a REFUND (`ref_receipt_id:`) goes to the
recipient of the original receipt. `total` is optional with `lines` (it must
equal sum(lines) + delivery_fee - discount) and required without them.
`mark_invoice_paid` and `cancel_invoice` take exactly one of `receipt_id:` or
`external_id:`. Amounts are Integer minor units (decimal strings on the wire);
`delivery_fee`/`discount` are omitted when zero. `currency` (an ISO 4217 code in
upper case, such as `USD`) and `locale` (a BCP 47 language tag of the receipt
text, such as `en-US`) are required; without them `create` raises
`ValidationError` before any request. A line's `qty` is any finite
real Numeric, always sent as a JSON number (a `Rational` or `BigDecimal` as a
Float); a `Complex`, NaN or infinite `qty` raises `ValidationError`. Responses
never contain the recipient phone. An unknown id on a read is an `APIError` with status 404.

`create`, `mark_invoice_paid` and `cancel_invoice` always send an
`Idempotency-Key` (1-128 letters, digits, `_`, `-`, `:`). The SDK never invents
a random one, so a retry cannot silently create a duplicate receipt. `create`
needs `idempotency_key:` or `external_id:`; with only `external_id:` the key is
`ext-` plus the first 40 hex characters of the SHA-256 of the external id (for
`order-42`: `ext-3bf8b157c4238eefe5ae4a66eca81c6b887d4dce`); with neither it
raises `ValidationError` before any request. Without a key, `mark_invoice_paid`
uses `paid-<receipt_id>` and `cancel_invoice` uses `cancel-<receipt_id>`
(`paid-ext-...` / `cancel-ext-...` when only `external_id:` is given). The
server stores the key for `create` for 24 hours; mark-paid and cancel are
idempotent by state.

Refusals raise `LinkConsole::ReceiptResultError` subclasses, which are
`APIError`s with `result` (full wire code), `code` (short code), `status_code`,
`request_id` and `receipt` (when attached):

| Short code | Class | HTTP |
| --- | --- | --- |
| `IDEMPOTENCY_CONFLICT` | `ReceiptIdempotencyConflictError` | 409 |
| `RECIPIENT_NOT_FOUND` | `RecipientNotFoundError` | 404 |
| `RECIPIENT_LIMIT` | `RecipientLimitError` | 429 |
| `MERCHANT_NOT_ENABLED` | `MerchantNotEnabledError` | 403 |
| `PHONE_SEND_NOT_ALLOWED` | `PhoneSendNotAllowedError` | 403 |
| `MINIAPP_NOT_IN_PROJECT` | `MiniappNotInProjectError` | 403 |
| `INVALID_TOTALS` | `InvalidTotalsError` | 422 |
| `REF_NOT_FOUND` | `RefNotFoundError` | 422 |
| `REFUND_EXCEEDS_TOTAL` | `RefundExceedsTotalError` | 422 |
| `SENDER_NOT_READY` | `SenderNotReadyError` | 503 |
| `NOT_FOUND` (mark-paid, cancel) | `ReceiptNotFoundError` | 404 |
| `NOT_INVOICE` (mark-paid, cancel) | `NotInvoiceError` | 422 |
| `INVOICE_CLOSED` (mark-paid, cancel) | `InvoiceClosedError` | 409 |

An unknown result raises the base `ReceiptResultError`. A refusal is final and
is never retried, even with HTTP 429 or 503 (`RecipientLimitError`,
`SenderNotReadyError`): try again later with the same key. Gateway errors
without a result code (408, 429, 5xx) are retried with the same key. An
`APIError` with HTTP 409 and no result code means the receipt cannot be changed
any more (its refund limit is reached). Auth and transport errors use the usual
SDK error classes. See
[examples/receipts_create_sale.rb](examples/receipts_create_sale.rb),
[examples/receipts_refund.rb](examples/receipts_refund.rb) and
[examples/receipts_invoice.rb](examples/receipts_invoice.rb).

## Idempotency

OTP and receipts writes use the `Idempotency-Key` header (receipts derive it from the external id or receipt id, see above); payments use their
required `operation_id`. Without a key the SDK generates a UUIDv4 for the call
and reuses it across its own retries. Pass a stable business key when a retry
can happen outside the current process:

```ruby
key = LinkConsole.new_idempotency_key # or "signup:user-123:attempt-1"
LinkConsole::Idempotency.valid?(key)  # => true
```

## HTTP client, timeouts and retries

```ruby
client = LinkConsole::Client.from_file(
  "link-oauth-client.json",
  timeout: 10,                       # seconds per request (open/write/read), default 10
  retry_config: LinkConsole::RetryConfig.new(max_retries: 2, initial_backoff: 0.1, max_backoff: 2.0),
  user_agent_suffix: "my-backend/1.4" # User-Agent: link-console-sdk-ruby/0.5.0 my-backend/1.4
)
LinkConsole::RetryConfig.none # disables retries
```

Retries apply only to calls with an idempotency key or that are retry-safe
(reads and payment mutations): connection errors, HTTP 408, 429, 500, 502, 503,
504 and `IDEMPOTENCY_KEY_CONFLICT` with `details.reason == "request_in_progress"`.
A business refusal (a body with a `result` code and no error code, such as a
receipts refusal) is final and never retried, whatever its status.
Backoff doubles from `initial_backoff` up to `max_backoff` with jitter. UserInfo
is never retried.

The default transport is `Net::HTTP` (one connection per request, no redirects,
no cookies; standard proxy environment variables apply). Customize it with a
block, or pass any object responding to `call(request)`:

```ruby
adapter = LinkConsole::HTTP::NetHTTPAdapter.new do |http|
  http.ca_file = "/etc/ssl/certs/corporate-ca.pem"
end
client = LinkConsole::Client.from_file("link-oauth-client.json", http_adapter: adapter)
```

A custom adapter receives `LinkConsole::HTTP::Request` (`http_method`, `url`,
`headers`, `body`, `timeout`, `max_body_bytes`) and returns
`LinkConsole::HTTP::Response` (`status`, lower-case `headers`, `body`); it must
raise when no HTTP response was received and must not follow redirects. Read at
most `max_body_bytes + 1` body bytes: a body over the limit, or a
`Content-Length` above it, makes a 2xx response an `InvalidResponseError`.

## Errors

Every exception inherits from `LinkConsole::Error` (only a wrong keyword
argument raises Ruby's own `ArgumentError`). String input must be valid UTF-8
(US-ASCII and binary Strings holding valid UTF-8 bytes are accepted); anything
else raises `ValidationError` (`ConfigError` for configuration,
`InvalidIdTokenError` for an ID token or nonce). A 2xx body that is not valid
UTF-8 JSON raises `InvalidResponseError`; invalid bytes in an error body become
U+FFFD in `APIError` fields.

```
LinkConsole::Error
├── ConfigError                 credentials or options (raised locally)
│   └── InvalidLoginConfigError
├── ValidationError             request input, raised before any I/O
├── InvalidResponseError        response does not match the contract
├── ConnectionError             no HTTP response (network failure, timeout)
├── InvalidIdTokenError         Login ID token rejected
├── LoginKeySourceError         Login discovery/signing keys unavailable
└── APIError                    non-2xx answer
    ├── AuthenticationError     INVALID_TOKEN, INSUFFICIENT_SCOPE, ERROR_CODE_UNAUTHENTICATED/PERMISSION_DENIED
    ├── IdempotencyError        IDEMPOTENCY_KEY_CONFLICT
    ├── RateLimitError          TOO_MANY_REQUESTS, ERROR_CODE_RATE_LIMITED (#retry_after)
    └── ReceiptResultError      receipts refusals (one subclass per short code)
```

```ruby
begin
  client.otp.send_code(phone: "+85251234567", code: "123456")
rescue LinkConsole::RateLimitError => e
  retry_later(e.retry_after)
rescue LinkConsole::AuthenticationError
  # credentials or token problem
rescue LinkConsole::APIError => e
  logger.warn("code=#{e.code} status=#{e.status_code} request_id=#{e.request_id}")
rescue LinkConsole::ConnectionError
  # network failure or timeout; safe to retry with the same idempotency key
end
```

`APIError` exposes `status_code`, `code`, `api_message` (the gateway message,
defaulting to the HTTP reason phrase), `details` (Hash), `request_id`
(`X-Request-Id` header or the ProtoJSON `request_id`) and `body` (raw, at most
1 MiB). `message` is the formatted
`link: API error CODE (status): api_message`. Error messages never include
tokens, private keys or phone numbers.

## Examples

See [`examples/`](examples). They read configuration from environment
variables (`LINK_KEY_FILE`, the key-file path; `LINK_API_BASE_URL`, an optional
API URL override, for the receipts examples).

| Example | What it shows |
| --- | --- |
| `send_otp.rb` | Send a one-time code. |
| `receipts_create_sale.rb` | Send a sale receipt and read it back (beta). |
| `receipts_refund.rb` | Refund part of an issued receipt, `LINK_RECEIPT_ID` (beta). |
| `receipts_invoice.rb` | Issue an invoice and mark it paid (beta). |
| `miniapp_payments.rb` | Test merchant payments lifecycle; refuses a non-test key-file. |

```sh
LINK_KEY_FILE=link-oauth-client.json LINK_PHONE=+15555550100 ruby -Ilib examples/send_otp.rb
LINK_KEY_FILE=link-oauth-client.json ruby -Ilib examples/receipts_create_sale.rb
```

## Development

```sh
bundle config set --local path vendor/bundle
bundle install
bundle exec rake          # tests + RuboCop
bundle exec rake test
bundle exec rake rubocop
gem build link_console_sdk.gemspec
```

Tests run against a local fake HTTP server on `127.0.0.1`; they make no network
requests. `test/fixtures/payments.json` is the shared payments contract fixture.

## License

MIT. See [LICENSE](LICENSE).
