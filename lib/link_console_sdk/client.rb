# frozen_string_literal: true

module LinkConsole
  # Server client for Link Console APIs. Build it from the JSON key-file you
  # download from Console ({.from_file}), its contents ({.from_json}) or
  # programmatically ({#initialize}). Thread-safe; reuse one instance.
  #
  #   client = LinkConsole::Client.from_file("link-oauth-client.json")
  #   client.otp.send_code(phone: "+85251234567", code: "123456")
  class Client
    SCOPE_OTP = "otp"
    SCOPE_PAYMENTS = "payments"
    SCOPE_RECEIPTS = "receipts"
    DEFAULT_TIMEOUT = 10

    # @return [OTP::Service]
    attr_reader :otp
    # @return [LoginService]
    attr_reader :login
    # @return [MiniAppsService]
    attr_reader :mini_apps
    # @return [Payments::Service]
    attr_reader :payments
    # @return [Receipts::Service]
    attr_reader :receipts

    # Loads the key-file at +path+. +base_url+ overrides the key-file's
    # api_base_url (and token_url); the issuer is kept.
    def self.from_file(path, **options)
      from_credentials(Credentials.from_file(path), **options)
    end

    # Builds a client from key-file JSON contents.
    def self.from_json(json, **options)
      from_credentials(Credentials.from_json(json), **options)
    end

    # Builds a client from loaded {Credentials}.
    def self.from_credentials(credentials, base_url: nil, **options)
      raise ConfigError, "credentials are required" unless credentials.is_a?(Credentials)

      unless base_url.nil?
        base_url = Credentials.text(base_url.to_s, "api_base_url")
        credentials = credentials.with_base_url(base_url) unless base_url.strip.empty?
      end
      allocate.tap { |client| client.send(:setup, credentials, **options) }
    end

    # Builds a client programmatically from a client_id, the OAuth client's
    # PEM (PKCS#8 Ed25519) private key and the API base URL. Prefer
    # {.from_file}.
    #
    # @param timeout [Numeric] seconds per HTTP request (default 10)
    # @param retry_config [RetryConfig] use {RetryConfig.none} to disable retries
    # @param user_agent_suffix [String, nil] appended to the User-Agent
    # @param http_adapter [#call, nil] see {HTTP}
    def initialize(client_id:, private_key:, base_url:, **options)
      base = Credentials.text(base_url.to_s, "api_base_url").strip.sub(%r{/+\z}, "")
      raise ConfigError, "base URL is required: use Client.from_file or pass base_url:" if base.empty?

      setup(Credentials.from_client_key(client_id: client_id, private_key: private_key, api_base_url: base), **options)
    end

    # Non-secret information about the loaded credentials.
    # @return [CredentialsInfo]
    def credentials_info
      @credentials.info
    end

    def inspect
      "#<#{self.class.name} client_id=#{@credentials.client_id.inspect} " \
        "api_base_url=#{@credentials.api_base_url.inspect}>"
    end

    private

    # +clock+ and +sleeper+ are injection points for tests.
    def setup(credentials, timeout: DEFAULT_TIMEOUT, retry_config: nil, user_agent_suffix: nil, http_adapter: nil,
              clock: nil, sleeper: nil)
      unless timeout.is_a?(Numeric) && timeout.positive?
        raise ConfigError,
              "timeout must be a positive number of seconds"
      end

      @credentials = credentials
      @settings = {
        http: http_adapter || HTTP::NetHTTPAdapter.new,
        timeout: timeout,
        retry_config: (retry_config || RetryConfig.new).normalized,
        user_agent: user_agent(user_agent_suffix),
        clock: clock || -> { Time.now },
        sleeper: sleeper || ->(seconds) { sleep(seconds) if seconds.positive? }
      }
      build_services
    end

    def user_agent(suffix)
      agent = "link-console-sdk-ruby/#{VERSION}"
      suffix = Internal::Text.utf8(suffix.to_s)&.strip
      raise ConfigError, "user_agent_suffix must be a UTF-8 string" if suffix.nil?

      suffix.empty? ? agent : "#{agent} #{suffix}"
    end

    def build_services
      user_transport = Internal::UserTransport.new(http: @settings[:http], base_url: @credentials.api_base_url,
                                                   user_agent: @settings[:user_agent], timeout: @settings[:timeout])
      @otp = OTP::Service.new(transport(SCOPE_OTP))
      @login = LoginService.new(user_transport)
      @mini_apps = MiniAppsService.new(user_transport)
      @payments = Payments::Service.new(transport(SCOPE_PAYMENTS))
      @receipts = Receipts::Service.new(transport(SCOPE_RECEIPTS))
    end

    # App token caches are isolated per scope and minted lazily on first use.
    def transport(scope)
      settings = @settings
      tokens = Internal::TokenSource.new(
        http: settings[:http], token_url: @credentials.token_url, client_id: @credentials.client_id,
        issuer: @credentials.issuer, private_key: @credentials.private_key, scope: scope,
        user_agent: settings[:user_agent], timeout: settings[:timeout], clock: settings[:clock]
      )
      Internal::Transport.new(http: settings[:http], base_url: @credentials.api_base_url, token_source: tokens,
                              user_agent: settings[:user_agent], retry_config: settings[:retry_config],
                              timeout: settings[:timeout], sleeper: settings[:sleeper])
    end
  end
end
