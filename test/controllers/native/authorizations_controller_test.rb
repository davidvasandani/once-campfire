require "test_helper"

class Native::AuthorizationsControllerTest < ActionDispatch::IntegrationTest
  STATE = "state-0123456789abcdef"
  ACCESS_TOKEN = "aGVhZGVy.cGF5bG9hZA.c2lnbmF0dXJl-_"

  setup do
    @params = { code_challenge: native_code_challenge, state: STATE }
  end

  test "signed out, the request goes to sign-in and comes back" do
    get new_native_authorization_url(@params)
    assert_redirected_to new_session_url

    post session_url, params: { email_address: users(:david).email_address, password: "secret123456" }
    assert_redirected_to new_native_authorization_url(@params)
  end

  test "new asks the signed-in person to allow the app" do
    sign_in :david
    get new_native_authorization_url(@params.merge(device_name: "David's <b>iPhone</b>"))

    assert_response :success
    assert_select "form[action=?][data-turbo=false]", native_authorization_url do
      assert_select "input[name=code_challenge][value=?]", native_code_challenge
      assert_select "input[name=state][value=?]", STATE
      assert_select "button", "Allow"
    end
    assert_select "strong", "David's <b>iPhone</b>"
    assert_select "a[href=?]", "campfire://native-authorization?error=access_denied&state=#{STATE}", "Cancel"
    assert_equal 0, Native::Authorization.count
  end

  test "new and create refuse a malformed request" do
    sign_in :david

    get new_native_authorization_url(code_challenge: "nope", state: STATE)
    assert_response :bad_request

    post native_authorization_url, params: { code_challenge: native_code_challenge, state: "short" }
    assert_response :bad_request
    assert_equal 0, Native::Authorization.count
  end

  test "create hands the app a code that redeems for the person who allowed it" do
    sign_in :david
    post native_authorization_url, params: @params

    assert_response :see_other
    callback = URI(response.location)
    query = Rack::Utils.parse_query(callback.query)

    assert_equal "campfire://native-authorization", "#{callback.scheme}://#{callback.host}"
    assert_equal %w[ code state ], query.keys.sort
    assert_equal STATE, query["state"]
    assert_equal users(:david), Native::Authorization.redeem(code: query["code"], code_verifier: NATIVE_CODE_VERIFIER)
  end

  test "create requires being signed in" do
    post native_authorization_url, params: @params

    assert_redirected_to new_session_url
    assert_equal 0, Native::Authorization.count
  end

  test "create issues nothing when the browser session ended while the page was open" do
    sign_in :david
    Native::Authorization.stubs(:issue).returns(nil)

    post native_authorization_url, params: @params.merge(device_name: "iPhone")
    assert_redirected_to new_session_url

    # Signing in again leads back to the question, not to the form's address.
    Native::Authorization.unstub(:issue)
    post session_url, params: { email_address: users(:david).email_address, password: "secret123456" }
    assert_redirected_to new_native_authorization_url(@params.merge(device_name: "iPhone"))
    follow_redirect!
    assert_select "button", "Allow"
  end

  test "create requires the form's CSRF token" do
    sign_in :david

    with_forgery_protection do
      assert_raises ActionController::InvalidCrossOriginRequest do
        post native_authorization_url, params: @params, headers: { "Sec-Fetch-Site" => "cross-site" }
      end
    end

    assert_equal 0, Native::Authorization.count
  end

  test "the Access token the browser came through goes back sealed to the app's key" do
    sign_in :david
    key = OpenSSL::PKey.generate_key("X25519")
    params = @params.merge(access_key: Base64.urlsafe_encode64(key.raw_public_key, padding: false))

    get new_native_authorization_url(params)
    assert_select "input[name=access_key][value=?]", params[:access_key]

    post native_authorization_url, params: params, headers: { "Cf-Access-Jwt-Assertion" => ACCESS_TOKEN }

    query = Rack::Utils.parse_query(URI(response.location).query)
    assert_equal %w[ access_token_box code state ], query.keys.sort
    assert_not_includes response.location, ACCESS_TOKEN
    assert_equal ACCESS_TOKEN, open_box(query["access_token_box"], key, context: STATE)
    assert_raises(OpenSSL::Cipher::CipherError) { open_box(query["access_token_box"], key, context: "another-state-0123456789") }
  end

  test "the Access cookie stands in for the header" do
    sign_in :david
    key = OpenSSL::PKey.generate_key("X25519")
    cookies["CF_Authorization"] = ACCESS_TOKEN
    post native_authorization_url, params: @params.merge(access_key: Base64.urlsafe_encode64(key.raw_public_key, padding: false))

    box = Rack::Utils.parse_query(URI(response.location).query)["access_token_box"]
    assert_equal ACCESS_TOKEN, open_box(box, key, context: STATE)
  end

  test "the Access token never goes back unsealed" do
    sign_in :david

    [ {}, { access_key: "short" }, { access_key: "!" * 43 } ].each do |extra|
      post native_authorization_url, params: @params.merge(extra), headers: { "Cf-Access-Jwt-Assertion" => ACCESS_TOKEN }

      assert_response :see_other
      assert_equal %w[ code state ], Rack::Utils.parse_query(URI(response.location).query).keys.sort
      assert_not_includes response.location, ACCESS_TOKEN
    end
  end

  test "something that isn't shaped like an Access token is left out" do
    sign_in :david
    key = Base64.urlsafe_encode64(OpenSSL::PKey.generate_key("X25519").raw_public_key, padding: false)

    [ "not a token", "a.b", "a.b.c\r\nSet-Cookie: x=1", "a." + "b" * 5000 + ".c" ].each do |token|
      post native_authorization_url, params: @params.merge(access_key: key), headers: { "Cf-Access-Jwt-Assertion" => token }

      assert_not_includes response.location, "access_token"
    end
  end

  test "a box sealed earlier still opens, as the app's own tests open it" do
    # The app's test suite opens this same box with this same key (SignInHandoffTests), which holds the two
    # implementations to each other.
    key = OpenSSL::PKey.new_raw_private_key("X25519", "private-key-for-the-box-tests-01".b)
    box = "y9ecGjbl_Sx55UNjzDr8qyHpV6D1YAyPhz63Gbd4lC7jSwT26p4EOHrmLxtjsV6wvLRV2411nIAagBDjjs1UdTFRLdXLUp-Ck8fGm-NHpNylkvCNDbM7ETRGL0aBuA"

    assert_equal ACCESS_TOKEN, open_box(box, key, context: STATE)
  end

  test "the redirect to the app is kept out of the log" do
    assert Rails.application.config.filter_redirect.any? { |filter| filter.match?("campfire://native-authorization?code=x") }
  end

  private
    def open_box(box, key, context:)
      raw = Base64.urlsafe_decode64(box)
      sender = OpenSSL::PKey.new_raw_public_key("X25519", raw[0, 32])
      secret = OpenSSL::KDF.hkdf key.derive(sender), salt: raw[0, 32] + key.raw_public_key, info: "campfire native access token", length: 32, hash: "SHA256"

      cipher = OpenSSL::Cipher.new("aes-256-gcm").decrypt
      cipher.key = secret
      cipher.iv = raw[32, 12]
      cipher.auth_tag = raw[-16, 16]
      cipher.auth_data = context
      cipher.update(raw[44...-16]) + cipher.final
    end

    def with_forgery_protection
      original = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = true
      yield
    ensure
      ActionController::Base.allow_forgery_protection = original
    end
end
