require "test_helper"

class Native::SessionsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @code = Native::Authorization.issue(session: users(:kevin).sessions.create!, code_challenge: native_code_challenge)
  end

  test "create trades the code and verifier for a session of the app's own" do
    assert_difference -> { users(:kevin).sessions.count }, +1 do
      post native_session_url, params: { code: @code, code_verifier: NATIVE_CODE_VERIFIER }, as: :json,
        headers: { "User-Agent" => "Campfire iOS/1.1 (Kevin's iPhone)" }
    end

    assert_response :created
    session = users(:kevin).sessions.last
    assert_equal session.token, response.parsed_body["token"]
    assert_equal({ "id" => users(:kevin).id, "name" => "Kevin" }, response.parsed_body["user"])
    assert_equal accounts(:signal).name, response.parsed_body["account"]["name"]
    assert_equal "Campfire iOS/1.1 (Kevin's iPhone)", session.user_agent
    assert_nil response.headers["Set-Cookie"]
  end

  test "create refuses the wrong verifier, and the code is spent" do
    assert_no_difference -> { Session.count } do
      post native_session_url, params: { code: @code, code_verifier: NATIVE_CODE_VERIFIER.reverse }, as: :json
      assert_response :unauthorized
      assert_equal "invalid_grant", response.parsed_body["error"]

      post native_session_url, params: { code: @code, code_verifier: NATIVE_CODE_VERIFIER }, as: :json
      assert_response :unauthorized
    end
  end

  test "create refuses a request without a code or verifier" do
    post native_session_url, params: { code: @code }, as: :json

    assert_response :bad_request
    assert_equal "invalid_request", response.parsed_body["error"]
  end

  test "show names the session's user" do
    get native_session_url, headers: native_headers

    assert_response :success
    assert_equal "David", response.parsed_body["user"]["name"]
    assert_nil response.parsed_body["token"]
  end

  test "show refuses no token, an unknown token and a cookie" do
    get native_session_url
    assert_response :unauthorized
    assert_equal "unauthorized", response.parsed_body["error"]

    get native_session_url, headers: { "Authorization" => "Bearer #{'x' * 24}" }
    assert_response :unauthorized

    sign_in :david
    get native_session_url
    assert_response :unauthorized
  end

  test "show refuses a deactivated user's leftover session" do
    session = sessions(:david_safari)
    users(:david).update_columns status: "deactivated"

    get native_session_url, headers: native_headers(session)

    assert_response :unauthorized
  end

  test "destroy ends the session, so its token stops working" do
    User.any_instance.expects(:reset_remote_connections).once

    delete native_session_url, headers: native_headers
    assert_response :no_content
    assert_not Session.exists?(sessions(:david_safari).id)

    get native_session_url, headers: native_headers
    assert_response :unauthorized
  end

  test "a password change ends the app's session" do
    headers = native_headers
    users(:david).update! password: "another-secret-123"

    get native_session_url, headers: headers
    assert_response :unauthorized
  end

  test "a bearer token doesn't sign the web in" do
    get root_url, headers: native_headers

    assert_redirected_to new_session_url
  end
end
