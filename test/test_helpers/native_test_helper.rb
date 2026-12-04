module NativeTestHelper
  NATIVE_CODE_VERIFIER = "native-test-verifier-0123456789-abcdefghijklmnop"

  def native_code_challenge(verifier = NATIVE_CODE_VERIFIER)
    Base64.urlsafe_encode64(Digest::SHA256.digest(verifier), padding: false)
  end

  def native_headers(session = sessions(:david_safari))
    { "Authorization" => "Bearer #{session.token}", "Accept" => "application/json" }
  end
end
