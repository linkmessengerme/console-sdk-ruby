# frozen_string_literal: true

# Official Ruby server SDK for Link Console: OTP delivery, Login with Link,
# Mini Apps UserInfo, Mini Apps merchant payments and online receipts.
module LinkConsole
end

require_relative "link_console_sdk/version"
require_relative "link_console_sdk/errors"
require_relative "link_console_sdk/http"
require_relative "link_console_sdk/internal/codec"
require_relative "link_console_sdk/internal/text"
require_relative "link_console_sdk/idempotency"
require_relative "link_console_sdk/credentials"
require_relative "link_console_sdk/internal/token_source"
require_relative "link_console_sdk/internal/transport"
require_relative "link_console_sdk/internal/user_transport"
require_relative "link_console_sdk/otp"
require_relative "link_console_sdk/userinfo"
require_relative "link_console_sdk/payments"
require_relative "link_console_sdk/receipts"
require_relative "link_console_sdk/login"
require_relative "link_console_sdk/client"
