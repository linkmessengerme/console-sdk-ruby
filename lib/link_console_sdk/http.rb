# frozen_string_literal: true

require "net/http"
require "uri"

module LinkConsole
  # Pluggable HTTP layer. The SDK talks to an adapter: any object responding to
  # +call(request)+ that returns an {HTTP::Response} and raises an exception
  # when no HTTP response was received. The default {HTTP::NetHTTPAdapter} uses
  # the standard library; pass your own adapter as +http_adapter:+ to add
  # proxies, custom TLS settings or instrumentation.
  #
  # Adapters must not follow redirects, store cookies or retry: the SDK owns
  # those decisions.
  module HTTP
    # An outgoing request.
    #
    # - +http_method+: "GET" or "POST"
    # - +url+: absolute URL String
    # - +headers+: Hash of header name => value
    # - +body+: String or nil
    # - +timeout+: seconds (open, write and read timeouts)
    # - +max_body_bytes+: read at most this many bytes plus one, so the SDK
    #   can tell a body that exceeds the limit from one that fits.
    Request = Struct.new(:http_method, :url, :headers, :body, :timeout, :max_body_bytes, keyword_init: true)

    # A received response. +headers+ keys are lower-case; +body+ is a binary
    # String (possibly truncated to +max_body_bytes + 1+). The SDK treats a
    # body over the limit, or a Content-Length above it, as oversized.
    Response = Struct.new(:status, :headers, :body, keyword_init: true)

    # Default adapter on top of Net::HTTP. One connection per request, no
    # redirects, no cookies.
    class NetHTTPAdapter
      # @param configure [Proc, nil] called with each Net::HTTP instance before
      #   it starts (for example to set a proxy, CA file or TLS version).
      def initialize(&configure)
        @configure = configure
      end

      def call(request)
        uri = URI.parse(request.url)
        http = Net::HTTP.new(uri.hostname, uri.port)
        http.use_ssl = uri.scheme == "https"
        timeout = request.timeout
        http.open_timeout = timeout
        http.read_timeout = timeout
        http.write_timeout = timeout
        @configure&.call(http)
        http.start { |conn| perform(conn, uri, request) }
      end

      private

      def perform(conn, uri, request)
        net_request = build(uri, request)
        conn.request(net_request) do |res|
          return read(res, request.max_body_bytes)
        end
      end

      def build(uri, request)
        klass = request.http_method == "GET" ? Net::HTTP::Get : Net::HTTP::Post
        net_request = klass.new(uri.request_uri)
        request.headers.each { |name, value| net_request[name] = value }
        net_request.body = request.body if request.body
        net_request
      end

      def read(res, limit)
        headers = {}
        res.each_header { |name, value| headers[name.downcase] = value }
        Response.new(status: res.code.to_i, headers: headers, body: read_body(res, limit))
      end

      # Streams at most limit + 1 bytes, whatever Content-Length declares.
      def read_body(res, limit)
        body = String.new(encoding: Encoding::BINARY)
        res.read_body do |chunk|
          body << chunk.b
          return body.byteslice(0, limit + 1) if limit && body.bytesize > limit
        end
        body
      end
    end
  end
end
