# Seals a short secret to a public key the app made for one sign-in, so it can ride in the callback URL without
# being readable there. Only the app holds the private key.
#
# X25519 agreement with a key made here for the one message, HKDF-SHA256 to an AES-256-GCM key, and the sign-in's
# state as associated data, so a box lifted into another sign-in's callback doesn't open. The result is
# base64url(sender public key (32) || nonce (12) || ciphertext || tag (16)), which is what CryptoKit calls a sealed
# box's combined form, behind the sender's key.
module Native::SealedBox
  extend self

  KEY_FORMAT = /\A[A-Za-z0-9_-]{43}\z/
  INFO = "campfire native access token"

  def seal(plaintext, to:, context:)
    recipient = OpenSSL::PKey.new_raw_public_key("X25519", Base64.urlsafe_decode64(to))
    sender = OpenSSL::PKey.generate_key("X25519")
    sender_public = sender.raw_public_key

    key = OpenSSL::KDF.hkdf sender.derive(recipient),
      salt: sender_public + recipient.raw_public_key, info: INFO, length: 32, hash: "SHA256"

    cipher = OpenSSL::Cipher.new("aes-256-gcm").encrypt
    cipher.key = key
    nonce = cipher.random_iv
    cipher.auth_data = context
    ciphertext = cipher.update(plaintext) + cipher.final

    Base64.urlsafe_encode64(sender_public + nonce + ciphertext + cipher.auth_tag, padding: false)
  rescue ArgumentError, OpenSSL::OpenSSLError
    nil
  end
end
