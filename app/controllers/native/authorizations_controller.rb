# The browser half of signing a native app in. The app opens this page in the system browser, where the person is
# signed in (or signs in first), and on their say-so it hands the app a single-use code through a redirect to the
# app's own URL scheme. See Native::Authorization for what the code is worth.
#
# Where the browser's request came through Cloudflare Access, the Access token it carried goes back with the code:
# the app's own requests have to pass Access too, as this same person, and it can't read the browser's cookie. It
# goes back sealed to a key the app made for this sign-in (Native::SealedBox), never as itself: a URL gets seen in
# more places than a header does.
class Native::AuthorizationsController < ApplicationController
  CALLBACK_URL = "campfire://native-authorization"

  STATE_FORMAT        = /\A[A-Za-z0-9_-]{16,128}\z/
  ACCESS_TOKEN_FORMAT = /\A[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\z/
  ACCESS_TOKEN_LIMIT  = 4096
  DEVICE_NAME_LIMIT   = 64

  before_action :ensure_valid_request

  def new
    @code_challenge, @state, @device_name, @access_key = code_challenge, state, device_name, access_key
    @cancel_url = callback_url(error: "access_denied", state: state)
  end

  def create
    if code = Native::Authorization.issue(session: Current.session, code_challenge: code_challenge)
      redirect_to callback_url(code: code, state: state, access_token_box: sealed_access_token), allow_other_host: true, status: :see_other
    else
      # Signed out, or the password changed, while the page was open. After signing in again they're asked afresh.
      session[:return_to_after_authenticating] = new_native_authorization_url(
        { code_challenge: code_challenge, state: state, device_name: device_name, access_key: access_key }.compact)
      redirect_to new_session_url
    end
  end

  private
    def ensure_valid_request
      unless code_challenge.match?(Native::Authorization::CODE_CHALLENGE_FORMAT) && state.match?(STATE_FORMAT)
        render plain: "This sign-in request isn't valid. Go back to the app and try again.", status: :bad_request
      end
    end

    def code_challenge
      params[:code_challenge].to_s
    end

    def state
      params[:state].to_s
    end

    def device_name
      params[:device_name].to_s.squish.truncate(DEVICE_NAME_LIMIT).presence
    end

    # The app's public key for this sign-in. Without one, no Access token is returned.
    def access_key
      params[:access_key].to_s[Native::SealedBox::KEY_FORMAT]
    end

    def sealed_access_token
      if access_key && (token = access_token)
        Native::SealedBox.seal(token, to: access_key, context: state)
      end
    end

    def callback_url(**query)
      "#{CALLBACK_URL}?#{query.compact.to_query}"
    end

    def access_token
      token = request.headers["Cf-Access-Jwt-Assertion"].presence || request.cookies["CF_Authorization"]
      token if token.to_s.match?(ACCESS_TOKEN_FORMAT) && token.bytesize <= ACCESS_TOKEN_LIMIT
    end
end
