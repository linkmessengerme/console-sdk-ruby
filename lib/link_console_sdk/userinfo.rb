# frozen_string_literal: true

module LinkConsole
  # Fresh profile from a Login user access token. Optional fields are nil when
  # not authorized; +phone_number_verified+ is nil whenever +phone_number+ is.
  LoginUserInfo = Struct.new(:sub, :name, :preferred_username, :picture, :phone_number, :phone_number_verified,
                             keyword_init: true)

  # Mini App profile block.
  MiniAppProfile = Struct.new(:name, :username, :avatar_url, keyword_init: true)

  # Fresh profile from a Mini App +ma_+ token.
  MiniAppUserInfo = Struct.new(:sub, :profile, :phone_number, :phone_number_verified, keyword_init: true)

  # @api private
  module UserInfoSupport
    PHONE = /\A\+[0-9]{7,15}\z/

    module_function

    def expected_subject!(expected)
      return nil if expected.nil?

      expected = Internal::Text.utf8(expected)
      return expected if expected && !expected.empty? && expected.bytesize <= 255

      raise ValidationError, "expected subject must be non-empty and at most 255 bytes"
    end

    def invalid!
      raise InvalidResponseError, "invalid API response"
    end

    def object!(value)
      value.is_a?(Hash) ? value : invalid!
    end

    def string(wire, name)
      value = wire[name]
      value.nil? || value.is_a?(String) ? value : invalid!
    end

    def boolean(wire, name)
      value = wire[name]
      [nil, true, false].include?(value) ? value : invalid!
    end

    # Validates sub, phone format and the expected subject.
    def identity!(wire, expected)
      sub = string(wire, "sub").to_s
      phone = string(wire, "phone_number")
      verified = boolean(wire, "phone_number_verified")
      invalid! if sub.empty? || sub.bytesize > 255 || (expected && sub != expected)
      invalid! if phone && !phone.match?(PHONE)
      [sub, phone, phone.nil? ? nil : verified]
    end
  end

  # +client.login+: Login UserInfo with a user access token.
  class LoginService
    PATH = "/oauth/v1/userinfo"

    # @api private
    def initialize(user_transport)
      @transport = user_transport
    end

    # Reads fresh data using a Login user access token. The SDK does not cache
    # the response, refresh the token or retry.
    #
    # @param access_token [String] the user's Login access token
    # @param expected_subject [String, nil] sub of your verified session
    # @return [LoginUserInfo]
    def get_user_info(access_token, expected_subject: nil)
      raise ValidationError, "a valid user access token is required" unless
        Internal::UserTransport.valid_token?(access_token)

      expected = UserInfoSupport.expected_subject!(expected_subject)
      wire = UserInfoSupport.object!(@transport.get_json(PATH, access_token))
      sub, phone, verified = UserInfoSupport.identity!(wire, expected)
      LoginUserInfo.new(
        sub: sub, name: UserInfoSupport.string(wire, "name"),
        preferred_username: UserInfoSupport.string(wire, "preferred_username"),
        picture: UserInfoSupport.string(wire, "picture"), phone_number: phone, phone_number_verified: verified
      ).freeze
    end

    def inspect
      "#<#{self.class.name}>"
    end
  end

  # +client.mini_apps+: Mini Apps UserInfo with the short-lived +ma_+ token.
  class MiniAppsService
    PATH = "/miniapps/v1/userinfo"
    TOKEN = /\Ama_[A-Za-z0-9_-]{43}\z/

    # @api private
    def initialize(user_transport)
      @transport = user_transport
    end

    def self.valid_token?(token)
      token = Internal::Text.utf8(token)
      !token.nil? && token.match?(TOKEN)
    end

    # Reads fresh data using the +ma_+ token from Mini App init.
    #
    # @param access_token [String] 46-character +ma_+ token
    # @param expected_subject [String, nil] sub of your verified session
    # @return [MiniAppUserInfo]
    def get_user_info(access_token, expected_subject: nil)
      raise ValidationError, "a valid user access token is required" unless self.class.valid_token?(access_token)

      expected = UserInfoSupport.expected_subject!(expected_subject)
      wire = UserInfoSupport.object!(@transport.get_json(PATH, access_token))
      sub, phone, verified = UserInfoSupport.identity!(wire, expected)
      MiniAppUserInfo.new(sub: sub, profile: profile(wire["profile"]), phone_number: phone,
                          phone_number_verified: verified).freeze
    end

    def inspect
      "#<#{self.class.name}>"
    end

    private

    def profile(value)
      return nil if value.nil?

      wire = UserInfoSupport.object!(value)
      MiniAppProfile.new(name: UserInfoSupport.string(wire, "name"), username: UserInfoSupport.string(wire, "username"),
                         avatar_url: UserInfoSupport.string(wire, "avatar_url")).freeze
    end
  end
end
