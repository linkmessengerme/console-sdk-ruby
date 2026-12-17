# frozen_string_literal: true

module LinkConsole
  # Mini Apps merchant payments contract (scope +payments+). Int64 values are
  # Ruby Integers (decimal strings on the wire); amounts are minor currency
  # units. Enum values are the full wire strings; unknown values are kept as is.
  module Payments
    # CreateOrder business results.
    module CreateOrderResult
      UNSPECIFIED = "CREATE_ORDER_RESULT_CODE_UNSPECIFIED"
      OK = "CREATE_ORDER_RESULT_CODE_OK"
      PAYMENT_ACCESS_NOT_APPROVED = "CREATE_ORDER_RESULT_CODE_PAYMENT_ACCESS_NOT_APPROVED"
      PAYMENT_ACCESS_REVOKED = "CREATE_ORDER_RESULT_CODE_PAYMENT_ACCESS_REVOKED"
      METHOD_NOT_AVAILABLE = "CREATE_ORDER_RESULT_CODE_METHOD_NOT_AVAILABLE"
      IDEMPOTENCY_CONFLICT = "CREATE_ORDER_RESULT_CODE_IDEMPOTENCY_CONFLICT"
    end

    # CancelOrder business results.
    module CancelOrderResult
      UNSPECIFIED = "CANCEL_ORDER_RESULT_CODE_UNSPECIFIED"
      OK = "CANCEL_ORDER_RESULT_CODE_OK"
      ORDER_EXPIRED = "CANCEL_ORDER_RESULT_CODE_ORDER_EXPIRED"
      ALREADY_PAID = "CANCEL_ORDER_RESULT_CODE_ALREADY_PAID"
      IDEMPOTENCY_CONFLICT = "CANCEL_ORDER_RESULT_CODE_IDEMPOTENCY_CONFLICT"
      ATTEMPT_IN_PROGRESS = "CANCEL_ORDER_RESULT_CODE_ATTEMPT_IN_PROGRESS"
      CANCELLED = "CANCEL_ORDER_RESULT_CODE_CANCELLED"
    end

    # RecordFulfillment business results.
    module RecordFulfillmentResult
      UNSPECIFIED = "RECORD_FULFILLMENT_RESULT_CODE_UNSPECIFIED"
      OK = "RECORD_FULFILLMENT_RESULT_CODE_OK"
      IDEMPOTENCY_CONFLICT = "RECORD_FULFILLMENT_RESULT_CODE_IDEMPOTENCY_CONFLICT"
      FULFILLMENT_CONFLICT = "RECORD_FULFILLMENT_RESULT_CODE_FULFILLMENT_CONFLICT"
    end

    # Order environment.
    module Environment
      UNSPECIFIED = "ENVIRONMENT_UNSPECIFIED"
      TEST = "ENVIRONMENT_TEST"
      LIVE = "ENVIRONMENT_LIVE"
    end

    # Product kind.
    module ProductKind
      UNSPECIFIED = "PRODUCT_KIND_UNSPECIFIED"
      CONSUMABLE = "PRODUCT_KIND_CONSUMABLE"
      NON_CONSUMABLE = "PRODUCT_KIND_NON_CONSUMABLE"
    end

    # Test-environment payment outcome.
    module TestOutcome
      UNSPECIFIED = "TEST_OUTCOME_UNSPECIFIED"
      SUCCESS = "TEST_OUTCOME_SUCCESS"
      INSUFFICIENT = "TEST_OUTCOME_INSUFFICIENT"
      DELAYED = "TEST_OUTCOME_DELAYED"
    end

    # Order status.
    module OrderStatus
      UNSPECIFIED = "ORDER_STATUS_UNSPECIFIED"
      OPEN = "ORDER_STATUS_OPEN"
      PROCESSING = "ORDER_STATUS_PROCESSING"
      PAID = "ORDER_STATUS_PAID"
      CANCELLED = "ORDER_STATUS_CANCELLED"
      EXPIRED = "ORDER_STATUS_EXPIRED"
    end

    # Fulfillment status.
    module FulfillmentStatus
      UNSPECIFIED = "FULFILLMENT_STATUS_UNSPECIFIED"
      NOT_REQUESTED = "FULFILLMENT_STATUS_NOT_REQUESTED"
      PENDING = "FULFILLMENT_STATUS_PENDING"
      FULFILLED = "FULFILLMENT_STATUS_FULFILLED"
    end

    # Backend-priced product snapshot (+version+ > 0).
    ProductSnapshot = Struct.new(:sku, :version, :name, :kind, keyword_init: true)
    # Payment terms (+amount_minor+ > 0, minor currency units). +payment_method+
    # is the wire field +method+ (renamed so it does not shadow Object#method).
    PaymentTerms = Struct.new(:amount_minor, :currency, :payment_method, keyword_init: true)
    # Offer recorded on an order (+payment_method+ is the wire field +method+).
    Offer = Struct.new(:offer_id, :version, :amount_minor, :currency, :payment_method, keyword_init: true)
    # Merchant order. Timestamps are Time (UTC, nanoseconds kept) or nil.
    Order = Struct.new(:order_id, :app_id, :environment, :merchant_order_id, :buyer_sub, :product, :offer, :status,
                       :fulfillment_status, :created_at, :expires_at, :revision, :paid_at, keyword_init: true)
    # Checkout returned by a successful create.
    Checkout = Struct.new(:order, :checkout_session_id, :method_available, keyword_init: true)

    CreateOrderResponse = Struct.new(:result, :checkout, keyword_init: true)
    GetOrderResponse = Struct.new(:order, keyword_init: true)
    GetOrderByMerchantReferenceResponse = Struct.new(:order, keyword_init: true)
    CancelOrderResponse = Struct.new(:result, :order, keyword_init: true)
    RecordFulfillmentResponse = Struct.new(:result, :order, keyword_init: true)

    # @api private
    # Strict ProtoJSON decoding of payment responses.
    module Decoder
      module_function

      def invalid!
        raise InvalidResponseError, "invalid payment response", cause: nil
      end

      def object(value)
        return nil if value.nil?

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

      def bool(wire, name)
        value = wire[name]
        return false if value.nil?

        [true, false].include?(value) ? value : invalid!
      end

      def time(wire, name)
        value = wire[name]
        return nil if value.nil?

        Internal::Codec.parse_time(value) || invalid!
      end

      def product(value)
        wire = object(value) or return nil
        ProductSnapshot.new(sku: str(wire, "sku"), version: int64(wire, "version"), name: str(wire, "name"),
                            kind: str(wire, "kind")).freeze
      end

      def offer(value)
        wire = object(value) or return nil
        Offer.new(offer_id: str(wire, "offer_id"), version: int64(wire, "version"),
                  amount_minor: int64(wire, "amount_minor"), currency: str(wire, "currency"),
                  payment_method: str(wire, "method")).freeze
      end

      def order(value)
        wire = object(value) or return nil
        Order.new(
          order_id: str(wire, "order_id"), app_id: str(wire, "app_id"), environment: str(wire, "environment"),
          merchant_order_id: str(wire, "merchant_order_id"), buyer_sub: str(wire, "buyer_sub"),
          product: product(wire["product"]), offer: offer(wire["offer"]), status: str(wire, "status"),
          fulfillment_status: str(wire, "fulfillment_status"), created_at: time(wire, "created_at"),
          expires_at: time(wire, "expires_at"), revision: int64(wire, "revision"), paid_at: time(wire, "paid_at")
        ).freeze
      end

      def checkout(value)
        wire = object(value) or return nil
        Checkout.new(order: order(wire["order"]), checkout_session_id: str(wire, "checkout_session_id"),
                     method_available: bool(wire, "method_available")).freeze
      end
    end

    # +client.payments+: merchant operations. It does not perform native
    # checkout, OTP confirmation or the item grant itself. Business results
    # are returned (inspect +result+), never raised or retried.
    class Service
      BASE = "/sdk/v1/miniapps/payments/orders"
      UUID = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/
      NIL_UUID = "00000000-0000-0000-0000-000000000000"

      # @api private
      def initialize(transport)
        @transport = transport
      end

      # Snapshots a backend-priced purchase. Persist the request and its
      # operation UUID before sending it; retry it unchanged after an uncertain
      # result. A returned response does not imply success: inspect +result+.
      #
      # @param product [ProductSnapshot, Hash]
      # @param payment [PaymentTerms, Hash]
      # @return [CreateOrderResponse]
      def create_order(app_id:, operation_id:, merchant_order_id:, buyer_sub:, product:, payment:, test_outcome: nil)
        body = create_body(product, payment)
        body.merge!("app_id" => text(app_id), "operation_id" => operation_id,
                    "merchant_order_id" => text(merchant_order_id), "buyer_sub" => text(buyer_sub))
        invalid_request! unless operation?(operation_id)
        outcome = test_outcome.nil? ? "" : text(test_outcome.to_s)
        body["test_outcome"] = outcome unless outcome.empty?
        wire = call("", body)
        result = Decoder.str(wire, "result")
        checkout = Decoder.checkout(wire["checkout"])
        if result.empty? || result == CreateOrderResult::UNSPECIFIED ||
           (result == CreateOrderResult::OK && (checkout&.order.nil? || checkout.checkout_session_id.empty?))
          Decoder.invalid!
        end
        CreateOrderResponse.new(result: result, checkout: checkout).freeze
      end

      # @return [GetOrderResponse]
      def get_order(app_id:, order_id:)
        order = Decoder.order(call("/get", { "app_id" => text(app_id), "order_id" => text(order_id) })["order"])
        order or Decoder.invalid!
        GetOrderResponse.new(order: order).freeze
      end

      # @return [GetOrderByMerchantReferenceResponse]
      def get_order_by_merchant_reference(app_id:, merchant_order_id:)
        body = { "app_id" => text(app_id), "merchant_order_id" => text(merchant_order_id) }
        order = Decoder.order(call("/by-merchant-reference", body)["order"])
        order or Decoder.invalid!
        GetOrderByMerchantReferenceResponse.new(order: order).freeze
      end

      # Cancellation is not a refund. Inspect +result+, including
      # ALREADY_PAID and ATTEMPT_IN_PROGRESS.
      #
      # @return [CancelOrderResponse]
      def cancel_order(app_id:, order_id:, operation_id:)
        invalid_request! unless operation?(operation_id)
        body = { "app_id" => text(app_id), "order_id" => text(order_id), "operation_id" => operation_id }
        result, order = result_and_order(call("/cancel", body), CancelOrderResult)
        CancelOrderResponse.new(result: result, order: order).freeze
      end

      # Records a grant already committed with a durable receipt in your
      # database after observing PAID. It does not grant the item itself.
      #
      # @return [RecordFulfillmentResponse]
      def record_fulfillment(app_id:, order_id:, operation_id:, receipt_id:, sku:, product_version:, buyer_sub:)
        invalid_request! unless operation?(operation_id) && positive_int64?(product_version)
        body = { "app_id" => text(app_id), "order_id" => text(order_id), "operation_id" => operation_id,
                 "receipt_id" => text(receipt_id), "sku" => text(sku), "product_version" => product_version.to_s,
                 "buyer_sub" => text(buyer_sub) }
        result, order = result_and_order(call("/fulfillment", body), RecordFulfillmentResult)
        RecordFulfillmentResponse.new(result: result, order: order).freeze
      end

      def inspect
        "#<#{self.class.name}>"
      end

      private

      def call(suffix, body)
        wire = @transport.post_json(BASE + suffix, body, retry_safe: true)
        wire.is_a?(Hash) ? wire : Decoder.invalid!
      end

      def create_body(product, payment)
        product = coerce(product, ProductSnapshot)
        payment = coerce(payment, PaymentTerms)
        invalid_request! unless product && payment && positive_int64?(product.version) &&
                                positive_int64?(payment.amount_minor)
        { "product" => { "sku" => text(product.sku), "version" => product.version.to_s, "name" => text(product.name),
                         "kind" => text(product.kind) },
          "payment" => { "amount_minor" => payment.amount_minor.to_s, "currency" => text(payment.currency),
                         "method" => text(payment.payment_method) } }
      end

      def result_and_order(wire, codes)
        result = Decoder.str(wire, "result")
        order = Decoder.order(wire["order"])
        if result.empty? || result == codes::UNSPECIFIED || (result != codes::IDEMPOTENCY_CONFLICT && order.nil?)
          Decoder.invalid!
        end
        [result, order]
      end

      def invalid_request!
        raise ValidationError, "invalid payment request"
      end

      def operation?(id)
        id = Internal::Text.utf8(id)
        !id.nil? && id.match?(UUID) && id != NIL_UUID
      end

      def positive_int64?(value)
        Internal::Codec.int64?(value) && value.positive?
      end

      def text(value)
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
    end
  end
end
