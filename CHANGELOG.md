# Changelog

## 0.5.0 — Unreleased

First release of the Ruby SDK, at feature parity with the Go, Node and Python
SDKs 0.4.0, plus online receipts and Login `device_trust`.

Receipts never use a random idempotency key: `create` needs `idempotency_key:` or `external_id:` (key `ext-` +
40 hex of SHA-256), mark-paid/cancel default to `paid-<id>` / `cancel-<id>`; unknown receipt kinds are kept.

The first version is 0.5.0 so that it matches the Go, Node and Python SDKs release that adds receipts.

- Credentials: Console key-file (`link_oauth_client`) from a file, JSON or
  programmatically; `base_url:` override; `credentials_info` without the key.
- OAuth2 `client_credentials` with an Ed25519 `private_key_jwt` assertion; lazily
  minted, thread-safe token caches per scope (`otp`, `payments`, `receipts`);
  single re-mint and resend on `401`.
- OTP: `client.otp.send_code` with phone normalization, locale, template and
  variables; `Idempotency-Key` always sent (UUIDv4 when not given).
- Login and Mini Apps UserInfo: `client.login.get_user_info`,
  `client.mini_apps.get_user_info` with optional `expected_subject:`; user bearer
  only, no retries, redirects, cookies or caching; bounded, validated JSON.
- `LinkConsole::LoginClient`: `verify_id_token` (EdDSA/JWKS, issuer, audience,
  `azp`, nonce, time checks before network) with a bounded shared key cache and
  rotation; `IdTokenClaims#device_trust` (`verified`, `unlocked`, `mismatch`,
  `none`; malformed claims become `""` and never reject a token).
- Mini Apps merchant payments: `create_order`, `get_order`,
  `get_order_by_merchant_reference`, `cancel_order`, `record_fulfillment`;
  lossless int64, nanosecond timestamps, business results returned, retries with
  an unchanged body; contract fixture tests.
- Online receipts: `create`, `get`, `get_by_external_id`, `mark_invoice_paid`,
  `cancel_invoice`; `Idempotency-Key` up to 128 characters; typed refusals
  (`ReceiptResultError` and one subclass per result code).
- Error hierarchy rooted at `LinkConsole::Error` with `APIError`,
  `AuthenticationError`, `IdempotencyError`, `RateLimitError`, `ConnectionError`,
  `ConfigError`, `ValidationError`, `InvalidResponseError` and Login errors;
  OTP envelope and ProtoJSON `ApiError` decoding.
- Configurable timeout, retry policy (`RetryConfig`, `RetryConfig.none`),
  User-Agent suffix and pluggable HTTP adapter (default `Net::HTTP`).
- Malformed input never escapes as a plain Ruby error: String input that is not
  valid UTF-8 raises `ValidationError` (`ConfigError` for configuration,
  `InvalidIdTokenError` for an ID token or nonce); a 2xx body that is not valid
  UTF-8 JSON raises `InvalidResponseError`.
- A response body over the 1 MiB cap (read past it, or declared by
  `Content-Length`) is read up to the cap; a 2xx one raises
  `InvalidResponseError` instead of decoding as `{}`.
- Receipts line `qty` is always a JSON number (`Rational`/`BigDecimal` sent as
  a Float); `Complex` and non-finite values raise `ValidationError` before I/O.
- Zero runtime dependencies; Ruby 3.1+.
- Receipts are in beta: they work once Link enables them for your project
  (until then every call raises `MerchantNotEnabledError`).
- `receipts.create` requires `currency` (ISO 4217, upper case, for example
  `USD`) and `locale` (BCP 47, for example `en-US`) and raises
  `ValidationError` without them, before any request.
- A business refusal (a non-2xx response with a `result` code and no error
  code) is final and never retried, even with HTTP 429 or 503; gateway errors
  without a result code are still retried with the same key.
- Examples `receipts_create_sale.rb`, `receipts_refund.rb` and
  `receipts_invoice.rb` replace `receipts.rb`.
