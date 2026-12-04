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

    post native_authorization_url, params: @params

    assert_redirected_to new_session_url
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

  test "the Access token the browser came through goes back with the code" do
    sign_in :david
    post native_authorization_url, params: @params, headers: { "Cf-Access-Jwt-Assertion" => ACCESS_TOKEN }

    assert_equal ACCESS_TOKEN, Rack::Utils.parse_query(URI(response.location).query)["access_token"]
  end

  test "the Access cookie stands in for the header" do
    sign_in :david
    cookies["CF_Authorization"] = ACCESS_TOKEN
    post native_authorization_url, params: @params

    assert_equal ACCESS_TOKEN, Rack::Utils.parse_query(URI(response.location).query)["access_token"]
  end

  test "something that isn't shaped like an Access token is left out" do
    sign_in :david

    [ "not a token", "a.b", "a.b.c\r\nSet-Cookie: x=1", "a." + "b" * 5000 + ".c" ].each do |token|
      post native_authorization_url, params: @params, headers: { "Cf-Access-Jwt-Assertion" => token }

      assert_not_includes response.location, "access_token"
    end
  end

  test "the redirect to the app is kept out of the log" do
    assert Rails.application.config.filter_redirect.any? { |filter| filter.match?("campfire://native-authorization?code=x") }
  end

  private
    def with_forgery_protection
      original = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = true
      yield
    ensure
      ActionController::Base.allow_forgery_protection = original
    end
end
