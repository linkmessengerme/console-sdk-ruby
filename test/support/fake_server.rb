# frozen_string_literal: true

require "socket"
require "uri"

# A tiny HTTP/1.1 server on 127.0.0.1 (random port) for tests. Each
# connection is handled in its own thread; the handler receives a Request and
# returns [status, headers, body]. Headers may override Content-Length (nil
# omits it).
class FakeServer
  Request = Struct.new(:http_method, :path, :query, :headers, :body, keyword_init: true) do
    def form
      URI.decode_www_form(body).to_h
    end

    def json
      JSON.parse(body)
    end
  end

  REASONS = { 200 => "OK", 302 => "Found", 401 => "Unauthorized", 404 => "Not Found" }.freeze

  attr_reader :requests

  def initialize(&handler)
    @handler = handler
    @server = TCPServer.new("127.0.0.1", 0)
    @requests = []
    @mutex = Mutex.new
    @threads = []
    @acceptor = Thread.new { accept_loop }
  end

  def port
    @server.addr[1]
  end

  def url
    "http://127.0.0.1:#{port}"
  end

  # Requests whose path matches.
  def requests_to(path)
    @mutex.synchronize { @requests.select { |request| request.path == path } }
  end

  def close
    @server.close
    @acceptor.join(1)
    @threads.each { |thread| thread.join(1) }
  rescue IOError
    nil
  end

  private

  def accept_loop
    loop do
      socket = @server.accept
      @threads << Thread.new(socket) { |client| serve(client) }
    end
  rescue IOError, Errno::EBADF
    nil
  end

  def serve(socket)
    request = read_request(socket)
    return unless request

    @mutex.synchronize { @requests << request }
    status, headers, body = @handler.call(request)
    write_response(socket, status, headers || {}, body.to_s)
  rescue StandardError => e
    warn "fake server: #{e.class}: #{e.message}"
  ensure
    socket.close unless socket.closed?
  end

  def read_request(socket)
    line = socket.gets("\r\n") or return nil
    verb, target, = line.split
    headers = {}
    while (header = socket.gets("\r\n")) && header != "\r\n"
      name, value = header.split(":", 2)
      headers[name.strip.downcase] = value.to_s.strip
    end
    length = headers["content-length"].to_i
    body = length.positive? ? socket.read(length) : ""
    path, query = target.split("?", 2)
    Request.new(http_method: verb, path: path, query: query, headers: headers, body: body)
  end

  def write_response(socket, status, headers, body)
    headers = headers.transform_keys(&:to_s)
    headers["Content-Length"] = body.bytesize.to_s unless headers.key?("Content-Length")
    headers.compact! # a nil value omits the header (nil Content-Length: body until close)
    headers["Connection"] = "close"
    head = "HTTP/1.1 #{status} #{REASONS.fetch(status, 'Status')}\r\n"
    headers.each { |name, value| head << "#{name}: #{value}\r\n" }
    socket.write(head, "\r\n", body)
  rescue IOError, SystemCallError
    nil
  end
end
