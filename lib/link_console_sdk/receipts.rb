# frozen_string_literal: true

module LinkConsole
  # A domain refusal of a receipts write call: a non-2xx answer carrying a
  # +result+ code. +code+ is the short code (for example "RECIPIENT_NOT_FOUND");
  # each known short code has its own subclass. Unknown results raise this
  # base class. A refusal is final: the SDK never retries it, even with HTTP
  # 429 or 503; try again later with the same key.
  class ReceiptResultError < APIError
    # @return [String] full wire code, e.g. "CREATE_RECEIPT_RESULT_CODE_RECIPIENT_NOT_FOUND"
    attr_reader :result
    # @return [Receipts::ReceiptRef, nil] the receipt the service attached, if any
    attr_reader :receipt

    def initialize(result:, receipt: nil, **kwargs)
      @result = result
      @receipt = receipt
      super(**kwargs)
    end

    # @return [String] the short code (same as +code+)
    def short_code
      code
    end
  end

  # Same key, different body; or the same external id under another key (409).
  class ReceiptIdempotencyConflictError < ReceiptResultError; end
  # The recipient is not a Link user (404).
  class RecipientNotFoundError < ReceiptResultError; end
  # The recipient's receipt limit is reached (429).
  class RecipientLimitError < ReceiptResultError; end
  # The merchant is not enabled for receipts (403).
  class MerchantNotEnabledError < ReceiptResultError; end
  # Sending receipts by phone is not allowed for this merchant (403).
  class PhoneSendNotAllowedError < ReceiptResultError; end
  # The Mini App is not in the project (403).
  class MiniappNotInProjectError < ReceiptResultError; end
  # Totals do not add up (422).
  class InvalidTotalsError < ReceiptResultError; end
  # The referenced receipt was not found (422).
  class RefNotFoundError < ReceiptResultError; end
  # The refund exceeds the receipt total (422).
  class RefundExceedsTotalError < ReceiptResultError; end
  # The receipt sender is not ready; retry later with the same key (503).
  class SenderNotReadyError < ReceiptResultError; end
  # The invoice was not found (404, mark-paid and cancel).
  class ReceiptNotFoundError < ReceiptResultError; end
  # The receipt is not an invoice (422, mark-paid and cancel).
  class NotInvoiceError < ReceiptResultError; end
  # The invoice is closed (409, mark-paid and cancel).
  class InvoiceClosedError < ReceiptResultError; end

  # Online receipts contract (scope +receipts+). Money is Integer minor units
  # (decimal strings on the wire). Responses never contain the recipient phone.
  module Receipts
    # Receipt kind.
    module Kind
      UNSPECIFIED = "RECEIPT_KIND_UNSPECIFIED"
      SALE = "RECEIPT_KIND_SALE"
      REFUND = "RECEIPT_KIND_REFUND"
      INVOICE = "RECEIPT_KIND_INVOICE"
    end

    # How the receipt was or will be paid.
    module PaymentMethod
      UNSPECIFIED = "PAYMENT_METHOD_UNSPECIFIED"
      CASH_COURIER = "PAYMENT_METHOD_CASH_COURIER"
      CARD_COURIER = "PAYMENT_METHOD_CARD_COURIER"
      CARD_ONLINE = "PAYMENT_METHOD_CARD_ONLINE"
      LINK_BALANCE = "PAYMENT_METHOD_LINK_BALANCE"
    end

    # Create result codes (wire values).
    module CreateResult
      OK = "CREATE_RECEIPT_RESULT_CODE_OK"
      IDEMPOTENCY_CONFLICT = "CREATE_RECEIPT_RESULT_CODE_IDEMPOTENCY_CONFLICT"
      RECIPIENT_NOT_FOUND = "CREATE_RECEIPT_RESULT_CODE_RECIPIENT_NOT_FOUND"
      RECIPIENT_LIMIT = "CREATE_RECEIPT_RESULT_CODE_RECIPIENT_LIMIT"
      MERCHANT_NOT_ENABLED = "CREATE_RECEIPT_RESULT_CODE_MERCHANT_NOT_ENABLED"
      PHONE_SEND_NOT_ALLOWED = "CREATE_RECEIPT_RESULT_CODE_PHONE_SEND_NOT_ALLOWED"
      MINIAPP_NOT_IN_PROJECT = "CREATE_RECEIPT_RESULT_CODE_MINIAPP_NOT_IN_PROJECT"
      INVALID_TOTALS = "CREATE_RECEIPT_RESULT_CODE_INVALID_TOTALS"
      REF_NOT_FOUND = "CREATE_RECEIPT_RESULT_CODE_REF_NOT_FOUND"
      REFUND_EXCEEDS_TOTAL = "CREATE_RECEIPT_RESULT_CODE_REFUND_EXCEEDS_TOTAL"
      SENDER_NOT_READY = "CREATE_RECEIPT_RESULT_CODE_SENDER_NOT_READY"
    end

    # Mark-paid result codes (wire values).
    module MarkPaidResult
      OK = "MARK_INVOICE_PAID_RESULT_CODE_OK"
      NOT_FOUND = "MARK_INVOICE_PAID_RESULT_CODE_NOT_FOUND"
      NOT_INVOICE = "MARK_INVOICE_PAID_RESULT_CODE_NOT_INVOICE"
      INVOICE_CLOSED = "MARK_INVOICE_PAID_RESULT_CODE_INVOICE_CLOSED"
    end

    # Cancel result codes (wire values).
    module CancelResult
      OK = "CANCEL_INVOICE_RESULT_CODE_OK"
      NOT_FOUND = "CANCEL_INVOICE_RESULT_CODE_NOT_FOUND"
      NOT_INVOICE = "CANCEL_INVOICE_RESULT_CODE_NOT_INVOICE"
      INVOICE_CLOSED = "CANCEL_INVOICE_RESULT_CODE_INVOICE_CLOSED"
    end

    # Short code => refusal class.
    ERROR_CLASSES = {
      "IDEMPOTENCY_CONFLICT" => ReceiptIdempotencyConflictError,
      "RECIPIENT_NOT_FOUND" => RecipientNotFoundError,
      "RECIPIENT_LIMIT" => RecipientLimitError,
      "MERCHANT_NOT_ENABLED" => MerchantNotEnabledError,
      "PHONE_SEND_NOT_ALLOWED" => PhoneSendNotAllowedError,
      "MINIAPP_NOT_IN_PROJECT" => MiniappNotInProjectError,
      "INVALID_TOTALS" => InvalidTotalsError,
      "REF_NOT_FOUND" => RefNotFoundError,
      "REFUND_EXCEEDS_TOTAL" => RefundExceedsTotalError,
      "SENDER_NOT_READY" => SenderNotReadyError,
      "NOT_FOUND" => ReceiptNotFoundError,
      "NOT_INVOICE" => NotInvoiceError,
      "INVOICE_CLOSED" => InvoiceClosedError
    }.freeze

    RESULT_PREFIXES = %w[CREATE_RECEIPT_RESULT_CODE_ MARK_INVOICE_PAID_RESULT_CODE_ CANCEL_INVOICE_RESULT_CODE_].freeze

    # Recipient by Mini App id and the verified subject.
    MiniappSubject = Struct.new(:app_id, :sub, keyword_init: true)
    # One receipt line. +unit_price+ and +amount+ are Integer minor units; +qty+ is Numeric.
    Line = Struct.new(:name, :pack, :qty, :unit_price, :amount, keyword_init: true)
    # How the receipt is or was paid. +payment_method+ is the wire field
    # +method+ (renamed so it does not shadow Object#method); see {PaymentMethod}.
    PaymentInfo = Struct.new(:payment_method, :label, keyword_init: true)
    # Short view returned by the write routes. +state+ is paid | awaiting |
    # cancelled | expired | declined | refunded; +delivery_status+ is pending |
    # awaiting_consent | queued | sent | delivered | read | failed; +verify_url+
    # is empty for test receipts.
    ReceiptRef = Struct.new(:id, :number, :kind, :state, :revision, :delivery_status, :verify_url, :issued_at,
                            keyword_init: true)
    # The merchant's read view of a receipt. +delivery_error+ says why delivery
    # failed (for example PRICE_NOT_SET); empty otherwise.
    Receipt = Struct.new(:id, :external_id, :number, :kind, :state, :revision, :delivery_status, :delivery_error,
                         :verify_url, :issued_at, :currency, :total, :refunded_total, :due_at, :paid_at, :lines,
                         keyword_init: true)

    # @api private
    module Decoder
      module_function

      def invalid!
        raise InvalidResponseError, "invalid receipts response", cause: nil
      end

      def object(value)
        value.is_a?(Hash) ? value : invalid!
      end

      def str(wire, name)
        value = wire[name]
        return "" if value.nil?

        value.is_a?(String) ? value : invalid!
      end

      def int64(wire, name)
        Internal::Codec.parse_int64(wire[name]) || invalid!
      end

      def uint32(wire, name)
        value = wire[name]
        return 0 if value.nil?

        value.is_a?(Integer) && value.between?(0, 0xFFFFFFFF) ? value : invalid!
      end

      def number(wire, name)
        value = wire[name]
        return 0.0 if value.nil?

        value.is_a?(Numeric) ? value.to_f : invalid!
      end

      def time(wire, name)
        value = wire[name]
        return nil if value.nil?

        Internal::Codec.parse_time(value) || invalid!
      end

      def id!(wire)
        id = str(wire, "id")
        id.empty? ? invalid! : id
      end

      def ref(value)
        wire = object(value)
        ReceiptRef.new(id: id!(wire), number: str(wire, "number"), kind: str(wire, "kind"), state: str(wire, "state"),
                       revision: uint32(wire, "revision"), delivery_status: str(wire, "delivery_status"),
                       verify_url: str(wire, "verify_url"), issued_at: time(wire, "issued_at")).freeze
      end

      def line(value)
        wire = object(value)
        Line.new(name: str(wire, "name"), pack: str(wire, "pack"), qty: number(wire, "qty"),
                 unit_price: int64(wire, "unit_price"), amount: int64(wire, "amount")).freeze
      end

      def receipt(value)
        wire = object(value)
        lines = wire["lines"]
        invalid! unless lines.nil? || lines.is_a?(Array)
        Receipt.new(
          id: id!(wire), external_id: str(wire, "external_id"), number: str(wire, "number"), kind: str(wire, "kind"),
          state: str(wire, "state"), revision: uint32(wire, "revision"), delivery_status: str(wire, "delivery_status"),
          delivery_error: str(wire, "delivery_error"), verify_url: str(wire, "verify_url"),
          issued_at: time(wire, "issued_at"), currency: str(wire, "currency"), total: int64(wire, "total"),
          refunded_total: int64(wire, "refunded_total"), due_at: time(wire, "due_at"), paid_at: time(wire, "paid_at"),
          lines: (lines || []).map { |item| line(item) }.freeze
        ).freeze
      end
    end

    # +client.receipts+. Writes always send an Idempotency-Key (never a random one, so a retry cannot create a
    # duplicate receipt); refusals raise {ReceiptResultError} subclasses.
    class Service
      BASE = "/sdk/v1/receipts"
      MAX_KEY_LENGTH = 128
      CURRENCY_PATTERN = /\A[A-Z]{3}\z/
      LOCALE_PATTERN = /\A[A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8})*\z/
      MAX_LOCALE_LENGTH = 35

      # @api private
      def initialize(transport)
        @transport = transport
      end

      # Issues a receipt. Set exactly one of +phone+ (E.164, only for merchants
      # allowed to send by phone) or +miniapp_subject+ for SALE and INVOICE; a
      # REFUND goes to the recipient of the original receipt. +total+ is optional
      # with +lines+ (it must equal sum(lines) + delivery_fee - discount) and
      # required without them. Returns the stored receipt when the same key and
      # body were already processed.
      #
      # +currency+ (required): ISO 4217 code in upper case, for example USD.
      # +locale+ (required): BCP 47 language tag of the receipt text, for example en-US.
      # Either one missing or malformed raises ValidationError before any request.
      #
      # Needs +idempotency_key:+ or +external_id:+. With only +external_id+ the
      # key is "ext-" plus the first 40 hex characters of its SHA-256; with
      # neither, ValidationError is raised before any request.
      #
      # @return [ReceiptRef]
      def create(kind:, external_id: nil, phone: nil, miniapp_subject: nil, number: nil, currency: nil, locale: nil,
                 lines: nil, delivery_fee: 0, discount: 0, payment: nil, purpose: nil, ref_receipt_id: nil,
                 due_at: nil, total: nil, idempotency_key: nil)
        body = recipient_body(kind, phone, miniapp_subject)
        body["currency"] = required_code(currency, CURRENCY_PATTERN, 3,
                                         "currency is required: an ISO 4217 code in upper case, such as USD")
        body["locale"] = required_code(locale, LOCALE_PATTERN, MAX_LOCALE_LENGTH,
                                       "locale is required: a BCP 47 language tag, such as en-US")
        put_texts(body, "external_id" => external_id, "number" => number, "purpose" => purpose,
                        "ref_receipt_id" => ref_receipt_id)
        put_amounts(body, lines, delivery_fee, discount, total)
        body["payment"] = wire_payment(payment) if payment
        body["due_at"] = timestamp(due_at) unless due_at.nil?
        write(BASE, body, CreateResult::OK, idempotency_key, create_default_key(body["external_id"]))
      end

      # Marks an invoice paid. Set exactly one of +receipt_id+ or
      # +external_id+; a nil +paid_at+ means now. Idempotent by state. Without a
      # key, "paid-<receipt_id>" is sent.
      #
      # @return [ReceiptRef]
      def mark_invoice_paid(receipt_id: nil, external_id: nil, payment: nil, paid_at: nil, idempotency_key: nil)
        body = invoice_ref(receipt_id, external_id)
        body["payment"] = wire_payment(payment) if payment
        body["paid_at"] = timestamp(paid_at) unless paid_at.nil?
        write("#{BASE}/invoices/mark-paid", body, MarkPaidResult::OK, idempotency_key, state_key("paid-", body))
      end

      # Cancels an invoice. Set exactly one of +receipt_id+ or +external_id+.
      # Idempotent by state. Without a key, "cancel-<receipt_id>" is sent.
      #
      # @return [ReceiptRef]
      def cancel_invoice(receipt_id: nil, external_id: nil, reason: nil, idempotency_key: nil)
        body = invoice_ref(receipt_id, external_id)
        put(body, "reason", optional_text(reason))
        write("#{BASE}/invoices/cancel", body, CancelResult::OK, idempotency_key, state_key("cancel-", body))
      end

      # Reads a receipt by id. An unknown id (or another merchant's) is an
      # {APIError} with status 404.
      #
      # @return [Receipt]
      def get(receipt_id)
        receipt_id = Internal::Text.utf8(receipt_id)
        invalid_request! unless receipt_id && !receipt_id.strip.empty?
        read("#{BASE}/get", { "receipt_id" => receipt_id })
      end

      # Reads a receipt by the merchant's external id.
      #
      # @return [Receipt]
      def get_by_external_id(external_id)
        external_id = Internal::Text.utf8(external_id)
        invalid_request! unless external_id && !external_id.strip.empty?
        read("#{BASE}/by-external-id", { "external_id" => external_id })
      end

      def inspect
        "#<#{self.class.name}>"
      end

      private

      def read(path, body)
        wire = @transport.post_json(path, body, retry_safe: true)
        Decoder.receipt(Decoder.object(wire)["receipt"])
      end

      def write(path, body, ok_result, idempotency_key, default_key)
        key = resolve_key(idempotency_key, default_key)
        begin
          wire = @transport.post_json(path, body, idempotency_key: key)
        rescue APIError => e
          raise refusal(e) || e
        end
        wire = Decoder.object(wire)
        Decoder.invalid! unless wire["result"] == ok_result
        Decoder.ref(wire["receipt"])
      end

      def resolve_key(key, default_key)
        text = key.nil? ? "" : Internal::Text.utf8(key.to_s)&.strip
        blank = text&.empty?
        if blank && default_key.nil?
          raise ValidationError, "invalid receipts request: set external_id or pass idempotency_key " \
                                 "(create never generates a random key, a retry could duplicate the receipt)"
        end
        Idempotency.resolve(blank ? default_key : key, max_length: MAX_KEY_LENGTH, message: "invalid Idempotency-Key")
      end

      def create_default_key(external_id)
        external_id && Idempotency.from_external_id(external_id)
      end

      # "paid-<receipt_id>" / "cancel-<receipt_id>"; "paid-ext-..." when only the external id is set.
      def state_key(prefix, body)
        id = body["receipt_id"]
        id ? "#{prefix}#{id}" : prefix + Idempotency.from_external_id(body["external_id"])
      end

      # Converts a non-2xx answer carrying a "result" code into a typed refusal.
      def refusal(error)
        wire = ErrorDecoder.parse(error.body)
        result = wire && wire["result"]
        return nil unless result.is_a?(String) && !result.empty?

        prefix = RESULT_PREFIXES.find { |candidate| result.start_with?(candidate) }
        short = prefix ? result.delete_prefix(prefix) : result
        klass = (prefix && ERROR_CLASSES[short]) || ReceiptResultError
        klass.new(status_code: error.status_code, code: short, message: "receipts refusal #{result}",
                  request_id: error.request_id, body: error.body, result: result, receipt: attached(wire["receipt"]))
      end

      def attached(value)
        return nil if value.nil?

        Decoder.ref(value)
      rescue InvalidResponseError
        nil
      end

      def invoice_ref(receipt_id, external_id)
        receipt_id = optional_text(receipt_id)
        external_id = optional_text(external_id)
        invalid_request! if receipt_id.empty? == external_id.empty?
        receipt_id.empty? ? { "external_id" => external_id } : { "receipt_id" => receipt_id }
      end

      def put(body, name, value)
        body[name] = value unless value.empty?
      end

      def recipient_body(kind, phone, miniapp_subject)
        kind = optional_text(kind)
        subject = coerce(miniapp_subject, MiniappSubject)
        phone = optional_text(phone)
        invalid_request! if kind.empty? || kind == Kind::UNSPECIFIED || (!phone.empty? && subject)
        body = { "kind" => kind }
        put(body, "phone", phone)
        if subject
          body["miniapp_subject"] = { "app_id" => optional_text(subject.app_id), "sub" => optional_text(subject.sub) }
        end
        body
      end

      def required_code(value, pattern, max_length, message)
        text = Internal::Text.utf8(value.is_a?(Symbol) ? value.to_s : value)
        raise ValidationError, message unless text && text.length <= max_length && text.match?(pattern)

        text
      end

      def put_texts(body, fields)
        fields.each { |name, value| put(body, name, optional_text(value)) }
      end

      # Money is a decimal string; delivery_fee and discount are omitted when
      # zero, total only when not given.
      def put_amounts(body, lines, delivery_fee, discount, total)
        wire_lines = Array(lines).map { |item| wire_line(coerce(item, Line)) }
        body["lines"] = wire_lines unless wire_lines.empty?
        body["delivery_fee"] = money(delivery_fee).to_s unless money(delivery_fee).zero?
        body["discount"] = money(discount).to_s unless money(discount).zero?
        body["total"] = money(total).to_s unless total.nil?
      end

      def wire_line(line)
        qty = qty(line.qty)
        wire = { "name" => optional_text(line.name) }
        pack = optional_text(line.pack)
        wire["pack"] = pack unless pack.empty?
        wire.merge("qty" => qty, "unit_price" => money(line.unit_price).to_s, "amount" => money(line.amount).to_s)
      end

      # qty is a double on the wire: always a JSON number. Integers and Floats
      # are sent as they are, other Real values (Rational, BigDecimal) as
      # Floats; Complex and non-finite values are refused.
      def qty(value)
        # The range check also refuses NaN and keeps to_f from warning.
        invalid_request! unless value.is_a?(Numeric) && value.real? && value.abs <= Float::MAX
        number = value.to_f
        invalid_request! unless number.finite?
        value.is_a?(Integer) || value.is_a?(Float) ? value : number
      end

      def wire_payment(payment)
        payment = coerce(payment, PaymentInfo)
        wire = { "method" => optional_text(payment.payment_method) }
        label = optional_text(payment.label)
        wire["label"] = label unless label.empty?
        wire
      end

      def money(value)
        return 0 if value.nil?

        Internal::Codec.int64?(value) ? value : invalid_request!
      end

      def timestamp(value)
        case value
        when Time then Internal::Codec.format_time(value)
        when String
          value = Internal::Text.utf8(value)
          value && Internal::Codec.parse_time(value) ? value : invalid_request!
        else invalid_request!
        end
      end

      def optional_text(value)
        return "" if value.nil?

        text = Internal::Text.utf8(value.is_a?(Symbol) ? value.to_s : value)
        text || invalid_request!
      end

      def coerce(value, klass)
        case value
        when nil then nil
        when klass then value
        when Hash then klass.new(**Internal::Text.struct_fields(value, klass) { invalid_request! })
        else invalid_request!
        end
      end

      def invalid_request!
        raise ValidationError, "invalid receipts request"
      end
    end
  end
end
