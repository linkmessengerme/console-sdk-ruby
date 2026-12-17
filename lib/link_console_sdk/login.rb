# frozen_string_literal: true

require "json"
require "openssl"
require "uri"

module LinkConsole
  # Device trust levels reported in {IdTokenClaims#device_trust}.
  module DeviceTrust
    # The genuine app on a genuine device.
    VERIFIED = "verified"
    # A hardware key on a device whose system cannot be trusted (unlocked
    # bootloader). Android only.
    UNLOCKED = "unlocked"
    # A genuine attestation of a different app.
    MISMATCH = "mismatch"
    # Nothing is known about the device.
    NONE = "none"
  end

  # Verified identity from a Login ID token (not permission to read phone
  # data). +device_trust+ is one of {DeviceTrust}, empty while device
  # attestation is off; an unknown well-formed value is passed through.
  IdTokenClaims = Struct.new(:issuer, :subject, :client_id, :nonce, :issued_at, :expires_at, :device_trust,
                             keyword_init: true)

  # Verifies Link Login ID tokens and reads fresh UserInfo without an app
  # private key. Reuse one client to share its bounded signing-key cache.
  # Thread-safe.
  class LoginClient
    NONCE = /\A[A-Za-z0-9_-]{32,256}\z/
    COMPACT = /\A[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\z/
    DEVICE_TRUST = /\A[a-z_]{1,32}\z/
    FORBIDDEN_HEADERS = %w[crit b64 jku jwk x5u x5c].freeze
    LOOPBACK = %w[localhost 127.0.0.1 ::1].freeze
    MAX_TIMEOUT = 5
    LEEWAY = 30
    MAX_SAFE_INTEGER = 9_007_199_254_740_991
    KEY_TTL = 300
    REFETCH_AFTER = 30
    RETRY_AFTER_FAILURE = 1
    MAX_DOCUMENT = 65_536
    ED25519_SPKI_PREFIX = ["302a300506032b6570032100"].pack("H*")

    # @param issuer [String] trusted Login issuer origin (no trailing slash)
    # @param client_ids [Array<String>] your backend's Login client IDs (1-32)
    # @param api_base_url [String, nil] regional API origin (defaults to issuer)
    # @param http_adapter [#call, nil] see {HTTP}
    # @param timeout [Numeric] seconds, capped at 5
    def initialize(issuer:, client_ids:, api_base_url: nil, http_adapter: nil, timeout: MAX_TIMEOUT, clock: nil)
      @issuer = self.class.origin(issuer)
      raise InvalidLoginConfigError unless @issuer == issuer

      @base = self.class.origin(api_base_url.nil? || api_base_url == "" ? @issuer : api_base_url)
      @client_ids = self.class.client_ids(client_ids)
      @http = http_adapter || HTTP::NetHTTPAdapter.new
      @timeout = timeout.is_a?(Numeric) && timeout.positive? && timeout < MAX_TIMEOUT ? timeout : MAX_TIMEOUT
      @clock = clock || -> { Time.now }
      @user_agent = "link-console-sdk-ruby/#{VERSION}"
      user_transport = Internal::UserTransport.new(http: @http, base_url: @base, user_agent: @user_agent,
                                                   timeout: @timeout)
      @login = LoginService.new(user_transport)
      @mutex = Mutex.new
      @loaded = ConditionVariable.new
      @keys = {}
      @expires = Time.at(0)
      @next_fetch = Time.at(0)
      @loading = false
      @key_error = nil
    end

    # @api private
    def self.origin(raw)
      raw = Internal::Text.utf8(raw)
      raise InvalidLoginConfigError unless raw && !raw.match?(/[\\ \t\r\n?#]/)

      uri = begin
        URI.parse(raw)
      rescue URI::InvalidURIError
        nil
      end
      raise InvalidLoginConfigError unless uri.is_a?(URI::HTTP) && uri.host && !uri.host.empty? &&
                                           uri.userinfo.nil? && ["", "/"].include?(uri.path)
      unless uri.scheme == "https" || (uri.scheme == "http" && LOOPBACK.include?(uri.hostname))
        raise InvalidLoginConfigError
      end

      raw.delete_suffix("/")
    end

    # @api private
    def self.client_ids(ids)
      raise InvalidLoginConfigError unless ids.is_a?(Array) && ids.length.between?(1, 32)

      ids.map do |id|
        id = Internal::Text.utf8(id)
        raise InvalidLoginConfigError unless id && !id.empty? && id.bytesize <= 40 && id.strip == id

        id
      end.freeze
    end

    # Reads fresh Login UserInfo with a user access token.
    # @see LoginService#get_user_info
    def get_user_info(access_token, expected_subject: nil)
      @login.get_user_info(access_token, expected_subject: expected_subject)
    end

    # Verifies a Login ID token. +expected_nonce+ must be the nonce your
    # backend stored BEFORE sign-in; this method does not consume it, so your
    # backend must atomically consume the login challenge once.
    #
    # @raise [InvalidIdTokenError] rejected token
    # @raise [LoginKeySourceError] discovery or signing keys unavailable
    # @return [IdTokenClaims]
    def verify_id_token(raw, expected_nonce)
      raw = Internal::Text.utf8(raw)
      expected_nonce = Internal::Text.utf8(expected_nonce)
      unless raw && raw.bytesize <= 8192 && raw.match?(COMPACT) && expected_nonce&.match?(NONCE)
        raise InvalidIdTokenError
      end

      encoded_header, encoded_claims, encoded_signature = raw.split(".")
      header = decode_segment(encoded_header)
      claims = decode_segment(encoded_claims)
      kid = check_header(header)
      # Reject wrong-purpose, issuer or nonce inputs before any network request.
      identity(claims, expected_nonce)
      key = key_for(kid)
      signature = Internal::Codec.b64url_decode(encoded_signature)
      raise InvalidIdTokenError unless signature && verify_signature(key, signature,
                                                                     "#{encoded_header}.#{encoded_claims}")

      identity(claims, expected_nonce)
    end

    def inspect
      "#<#{self.class.name} issuer=#{@issuer.inspect}>"
    end

    private

    def decode_segment(segment)
      bytes = Internal::Codec.b64url_decode(segment)
      raise InvalidIdTokenError if bytes.nil?

      value = begin
        Internal::Text.parse_json(bytes)
      rescue JSON::ParserError, EncodingError
        nil
      end
      raise InvalidIdTokenError unless value.is_a?(Hash)

      value
    end

    def check_header(header)
      kid = header["kid"]
      unless kid.is_a?(String) && !kid.empty? && kid.bytesize <= 128 && header["alg"] == "EdDSA" &&
             header["typ"] == "JWT" && FORBIDDEN_HEADERS.none? { |field| header.key?(field) }
        raise InvalidIdTokenError
      end

      kid
    end

    def verify_signature(key, signature, signing_input)
      key.verify(nil, signature, signing_input)
    rescue OpenSSL::PKey::PKeyError
      false
    end

    def text_claim(claims, name)
      value = claims[name]
      value.is_a?(String) ? value : ""
    end

    def audience(claims)
      aud = claims["aud"]
      return [aud] if aud.is_a?(String)
      return aud if aud.is_a?(Array) && aud.all?(String)

      nil
    end

    def identity(claims, expected_nonce)
      issuer = text_claim(claims, "iss")
      subject = text_claim(claims, "sub")
      nonce = text_claim(claims, "nonce")
      aud = audience(claims)
      unless aud && aud.length == 1 && @client_ids.include?(aud[0]) && text_claim(claims, "azp") == aud[0] &&
             issuer == @issuer && !subject.empty? && subject.bytesize <= 255 &&
             OpenSSL.secure_compare(nonce, expected_nonce)
        raise InvalidIdTokenError
      end
      raise InvalidIdTokenError if claims.key?("token_use")

      issued_at, expires_at = check_times(claims)
      IdTokenClaims.new(issuer: issuer, subject: subject, client_id: aud[0], nonce: nonce,
                        issued_at: Time.at(issued_at), expires_at: Time.at(expires_at),
                        device_trust: device_trust(claims)).freeze
    end

    def check_times(claims)
      iat = claims["iat"]
      exp = claims["exp"]
      now = @clock.call.to_i
      unless iat.is_a?(Integer) && exp.is_a?(Integer) && iat.positive? && exp > iat && exp <= MAX_SAFE_INTEGER &&
             iat <= now + LEEWAY && exp > now - LEEWAY
        raise InvalidIdTokenError
      end

      if claims.key?("nbf")
        nbf = claims["nbf"]
        raise InvalidIdTokenError unless nbf.is_a?(Integer) && nbf >= 0 && nbf <= now + LEEWAY
      end
      [iat, exp]
    end

    # Informational: a claim of an unexpected shape means "not reported" and
    # never rejects an otherwise valid token.
    def device_trust(claims)
      value = claims["device_trust"]
      value.is_a?(String) && value.match?(DEVICE_TRUST) ? value : ""
    end

    # Signing-key cache: keys live 5 minutes; after a successful load the next
    # fetch is allowed after 30 seconds (an unknown kid refetches at most that
    # often); a failed load can be retried after 1 second; concurrent loads are
    # coalesced.
    def key_for(kid)
      started = nil
      @mutex.synchronize do
        loop do
          now = @clock.call
          key = @keys[kid]
          return key if key && now < @expires

          if @loading
            @loaded.wait(@mutex)
            next
          end
          raise(@key_error || InvalidIdTokenError.new) if now < @next_fetch

          @loading = true
          started = now
          break
        end
      end
      finish_load(kid, started)
    end

    def finish_load(kid, started)
      keys = nil
      begin
        keys = load_keys
      ensure
        @mutex.synchronize { record_load(keys, started) }
      end
      key = keys[kid]
      raise InvalidIdTokenError unless key

      key
    end

    def record_load(keys, started)
      if keys
        @keys = keys
        @key_error = nil
        @expires = started + KEY_TTL
        @next_fetch = started + REFETCH_AFTER
      else
        @key_error = LoginKeySourceError.new
        @next_fetch = @clock.call + RETRY_AFTER_FAILURE
      end
      @loading = false
      @loaded.broadcast
    end

    def load_keys
      discovery = public_json("#{@base}/.well-known/openid-configuration")
      algorithms = discovery["id_token_signing_alg_values_supported"]
      unless discovery["issuer"] == @issuer && discovery["jwks_uri"] == "#{@base}/oauth/v1/jwks.json" &&
             algorithms.is_a?(Array) && algorithms.include?("EdDSA")
        raise LoginKeySourceError
      end

      parse_jwks(public_json(discovery["jwks_uri"]))
    end

    def parse_jwks(set)
      list = set["keys"]
      raise LoginKeySourceError unless list.is_a?(Array) && list.length.between?(1, 32)

      list.each_with_object({}) do |jwk, keys|
        raise LoginKeySourceError unless jwk.is_a?(Hash)

        kid = jwk["kid"]
        raise LoginKeySourceError unless valid_jwk?(jwk) && !keys.key?(kid)

        raw = Internal::Codec.b64url_decode(jwk["x"])
        raise LoginKeySourceError unless raw && raw.bytesize == 32

        keys[kid] = OpenSSL::PKey.read(ED25519_SPKI_PREFIX + raw)
      end
    rescue OpenSSL::PKey::PKeyError
      raise LoginKeySourceError, cause: nil
    end

    def valid_jwk?(jwk)
      kid = jwk["kid"]
      ops = jwk["key_ops"]
      kid.is_a?(String) && !kid.empty? && kid.bytesize <= 128 && jwk["kty"] == "OKP" && jwk["crv"] == "Ed25519" &&
        jwk["alg"] == "EdDSA" && jwk["use"] == "sig" && !jwk.key?("d") && jwk["x"].is_a?(String) &&
        (ops.nil? || ops == ["verify"])
    end

    def public_json(url)
      request = HTTP::Request.new(http_method: "GET", url: url, body: nil, timeout: @timeout,
                                  max_body_bytes: MAX_DOCUMENT,
                                  headers: { "Accept" => "application/json", "User-Agent" => @user_agent })
      response = begin
        @http.call(request)
      rescue StandardError
        nil
      end
      raise LoginKeySourceError, cause: nil unless response && trusted_document?(response)

      value = begin
        Internal::Text.parse_json(response.body)
      rescue JSON::ParserError, EncodingError
        nil
      end
      raise LoginKeySourceError unless value.is_a?(Hash)

      value
    end

    def trusted_document?(response)
      media = response.headers["content-type"].to_s.b.split(";").first.to_s.strip.downcase
      declared = response.headers["content-length"]
      response.status == 200 && media == "application/json" &&
        !(declared.is_a?(String) && declared.b.match?(/\A\d+\z/) && declared.to_i > MAX_DOCUMENT) &&
        response.body.to_s.bytesize <= MAX_DOCUMENT
    end
  end
end
