# frozen_string_literal: true

require "json"
require "openssl"
require "uri"

module LinkConsole
  # Public, non-secret view of the loaded credentials.
  CredentialsInfo = Struct.new(:type, :client_id, :project_id, :environment, :api_base_url, keyword_init: true)

  # A validated Console key-file (type "link_oauth_client") with the Ed25519
  # private key already parsed. The private key is never exposed by
  # +inspect+, +to_s+ or error messages.
  class Credentials
    TYPE_OAUTH_CLIENT = "link_oauth_client"
    FIELDS = %w[type client_id private_key token_url api_base_url issuer environment project_id].freeze
    PEM_BLOCK = /-----BEGIN ([A-Z0-9 ]+)-----\s.*?-----END \1-----/m

    attr_reader :type, :client_id, :token_url, :api_base_url, :issuer, :environment, :project_id

    # Loads a key-file from disk.
    def self.from_file(path)
      raise ConfigError, "credentials file path is required" if path.nil? || path.to_s.b.strip.empty?

      begin
        data = File.read(path.to_s)
      rescue SystemCallError, IOError, ArgumentError, EncodingError => e
        reason = e.class.name
      end
      raise ConfigError, "read credentials file failed (#{reason})", cause: nil if reason

      from_json(data)
    end

    # Parses key-file JSON contents.
    def self.from_json(json)
      fields = begin
        Internal::Text.parse_json(json.to_s)
      rescue JSON::ParserError, EncodingError
        nil
      end
      raise ConfigError, "decode credentials JSON failed", cause: nil unless fields.is_a?(Hash)

      from_hash(fields)
    end

    # Builds credentials from a key-file Hash (String or Symbol keys).
    def self.from_hash(fields)
      values = FIELDS.to_h do |name|
        value = fields.key?(name) ? fields[name] : fields[name.to_sym]
        text = value.nil? ? "" : Internal::Text.utf8(value)
        raise ConfigError, "credentials #{name} must be a UTF-8 string" if text.nil?

        [name.to_sym, text]
      end
      new(**values)
    end

    # Builds credentials programmatically; token_url and issuer derive from
    # +api_base_url+.
    def self.from_client_key(client_id:, private_key:, api_base_url:)
      new(type: TYPE_OAUTH_CLIENT, client_id: client_id.to_s, private_key: private_key.to_s,
          api_base_url: api_base_url.to_s)
    end

    def initialize(type:, client_id:, private_key:, api_base_url:, token_url: "", issuer: "", environment: "",
                   project_id: "")
      @type = self.class.text(type, "type").strip
      @client_id = self.class.text(client_id, "client_id").strip
      @token_url = self.class.text(token_url, "token_url").strip
      @api_base_url = self.class.text(api_base_url, "api_base_url").strip
      @issuer = self.class.text(issuer, "issuer").strip
      @environment = self.class.text(environment, "environment").strip
      @project_id = self.class.text(project_id, "project_id").strip
      private_key = self.class.text(private_key, "private_key")
      raise ConfigError, "credentials type must be #{TYPE_OAUTH_CLIENT.inspect}" unless @type == TYPE_OAUTH_CLIENT
      raise ConfigError, "credentials client_id is required" if @client_id.empty?

      @private_key = self.class.parse_private_key(private_key)
      normalize_urls!
      freeze
    end

    # Returns a copy pointed at another API origin; the issuer is kept.
    def with_base_url(base_url)
      base = self.class.text(base_url.to_s, "api_base_url").strip.sub(%r{/+\z}, "")
      copy = dup
      copy.instance_variable_set(:@api_base_url, base)
      copy.instance_variable_set(:@token_url, "#{base}/oauth/v1/token")
      self.class.validate_url!(base, "api_base_url")
      copy.freeze
    end

    # @api private
    attr_reader :private_key

    def info
      CredentialsInfo.new(type: type, client_id: client_id, project_id: project_id, environment: environment,
                          api_base_url: api_base_url).freeze
    end

    def inspect
      "#<#{self.class.name} client_id=#{client_id.inspect} environment=#{environment.inspect} " \
        "api_base_url=#{api_base_url.inspect}>"
    end
    alias to_s inspect

    # @api private
    # Returns +value+ as a valid UTF-8 String or raises ConfigError (never
    # echoing the value).
    def self.text(value, field)
      Internal::Text.utf8(value) || raise(ConfigError, "credentials #{field} must be a UTF-8 string")
    end

    # Parses a PKCS#8 PEM Ed25519 private key. Errors never echo the input.
    def self.parse_private_key(pem)
      match = PEM_BLOCK.match(pem.to_s.strip)
      raise ConfigError, "credentials private_key is not valid PEM" if match.nil?
      unless match[1] == "PRIVATE KEY"
        raise ConfigError,
              "credentials private_key must be a PKCS#8 PEM (BEGIN PRIVATE KEY)"
      end

      block = match[0]

      key = begin
        OpenSSL::PKey.read(block, "")
      rescue OpenSSL::PKey::PKeyError, ArgumentError
        nil
      end
      raise ConfigError, "credentials private_key could not be parsed", cause: nil if key.nil?
      raise ConfigError, "credentials private_key must be an Ed25519 key" unless key.oid == "ED25519"

      key
    end

    # Validates an http(s) URL with a host and no fragment.
    def self.validate_url!(raw, field)
      uri = begin
        URI.parse(raw.to_s.strip)
      rescue URI::InvalidURIError
        nil
      end
      raise ConfigError, "credentials #{field} is invalid", cause: nil if uri.nil?
      raise ConfigError, "credentials #{field} must use http or https" unless %w[http
                                                                                 https].include?(uri.scheme&.downcase)
      raise ConfigError, "credentials #{field} host is required" if uri.host.nil? || uri.host.empty?
      raise ConfigError, "credentials #{field} must not include a fragment" if uri.fragment && !uri.fragment.empty?

      uri
    end

    private

    def normalize_urls!
      self.class.validate_url!(@api_base_url, "api_base_url")
      base = @api_base_url.sub(%r{/+\z}, "")
      @token_url = "#{base}/oauth/v1/token" if @token_url.empty?
      @issuer = base if @issuer.empty?
      self.class.validate_url!(@token_url, "token_url")
    end
  end
end
