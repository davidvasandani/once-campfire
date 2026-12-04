require "test_helper"

class Native::AuthorizationTest < ActiveSupport::TestCase
  setup do
    @code = Native::Authorization.issue(session: sessions(:david_safari), code_challenge: native_code_challenge)
  end

  test "the code and its verifier redeem for the user who consented" do
    assert_equal users(:david), Native::Authorization.redeem(code: @code, code_verifier: NATIVE_CODE_VERIFIER)
  end

  test "only the code's digest is stored" do
    authorization = Native::Authorization.sole

    assert_equal Digest::SHA256.hexdigest(@code), authorization.code_digest
    assert_not_includes authorization.attributes.values.map(&:to_s), @code
  end

  test "a code redeems once" do
    assert Native::Authorization.redeem(code: @code, code_verifier: NATIVE_CODE_VERIFIER)
    assert_nil Native::Authorization.redeem(code: @code, code_verifier: NATIVE_CODE_VERIFIER)
  end

  test "the wrong verifier doesn't redeem, and spends the code" do
    assert_nil Native::Authorization.redeem(code: @code, code_verifier: NATIVE_CODE_VERIFIER.reverse)
    assert_nil Native::Authorization.redeem(code: @code, code_verifier: NATIVE_CODE_VERIFIER)
  end

  test "a malformed verifier doesn't redeem" do
    assert_nil Native::Authorization.redeem(code: @code, code_verifier: "short")
  end

  test "an unknown or blank code doesn't redeem" do
    assert_nil Native::Authorization.redeem(code: "nope", code_verifier: NATIVE_CODE_VERIFIER)
    assert_nil Native::Authorization.redeem(code: nil, code_verifier: NATIVE_CODE_VERIFIER)
    assert_equal 1, Native::Authorization.count
  end

  test "an expired code doesn't redeem" do
    travel Native::Authorization::EXPIRES_IN + 1.second

    assert_nil Native::Authorization.redeem(code: @code, code_verifier: NATIVE_CODE_VERIFIER)
  end

  test "a code doesn't redeem for someone deactivated since" do
    users(:david).deactivate

    assert_nil Native::Authorization.redeem(code: @code, code_verifier: NATIVE_CODE_VERIFIER)
  end

  test "a code allowed before a password change doesn't redeem after it" do
    users(:david).update! password: "another-secret-123"

    assert_nil Native::Authorization.redeem(code: @code, code_verifier: NATIVE_CODE_VERIFIER)
    assert_equal 0, users(:david).sessions.count
  end

  test "redeeming for a session spends the code and starts the session together" do
    session = nil
    assert_difference -> { users(:david).sessions.count }, +1 do
      session = Native::Authorization.redeem_for_session(code: @code, code_verifier: NATIVE_CODE_VERIFIER, user_agent: "Campfire iOS")
    end

    assert_equal users(:david), session.user
    assert_equal "Campfire iOS", session.user_agent
    assert_nil Native::Authorization.redeem_for_session(code: @code, code_verifier: NATIVE_CODE_VERIFIER)
  end

  test "the session starts inside the transaction that spends the code" do
    depth = nil
    Session.any_instance.stubs(:save).with { depth = Session.connection.open_transactions; true }.returns(true)

    Native::Authorization.redeem_for_session(code: @code, code_verifier: NATIVE_CODE_VERIFIER)

    assert_operator depth, :>=, 1
    assert_equal 0, Native::Authorization.count
  end

  test "a session that can't start leaves nothing behind but the spent code" do
    Session.any_instance.stubs(:valid?).returns(false)

    assert_no_difference -> { Session.count } do
      assert_nil Native::Authorization.redeem_for_session(code: @code, code_verifier: NATIVE_CODE_VERIFIER)
    end
    assert_equal 0, Native::Authorization.count, "the code is spent all the same"
  end

  test "nothing is issued for a browser session that has ended" do
    session = users(:jason).sessions.create!
    session.destroy

    assert_no_difference -> { Native::Authorization.count } do
      assert_nil Native::Authorization.issue(session: session, code_challenge: native_code_challenge)
    end
  end

  test "the browser session is checked inside the transaction that stores the authorization" do
    depth = nil
    Session.stubs(:exists?).with { depth = Session.connection.open_transactions; true }.returns(true)

    Native::Authorization.issue(session: users(:jason).sessions.create!, code_challenge: native_code_challenge)

    assert_operator depth, :>=, 1
  end

  test "issuing sweeps expired codes" do
    travel 2.minutes
    Native::Authorization.issue(session: users(:jason).sessions.create!, code_challenge: native_code_challenge)

    assert_equal [ users(:jason) ], Native::Authorization.all.map(&:user)
  end

  test "a malformed challenge isn't issued a code" do
    assert_raises(ActiveRecord::RecordInvalid) { Native::Authorization.issue(session: sessions(:david_safari), code_challenge: "plain") }
  end
end
