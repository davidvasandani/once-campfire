# A signed-in person's consent, in the browser, for one app to get a session of its own. The app sends a challenge
# along with the request, and is handed a code through the browser. Only whoever holds the verifier behind that
# challenge can turn the code into a session, so a code that leaks from the redirect is no use by itself (RFC 7636).
#
# The code works once and for a minute. Only its digest is stored.
class Native::Authorization < ApplicationRecord
  EXPIRES_IN = 1.minute

  CODE_CHALLENGE_FORMAT = /\A[A-Za-z0-9_-]{43}\z/
  CODE_VERIFIER_FORMAT  = /\A[A-Za-z0-9._~-]{43,128}\z/

  belongs_to :user

  validates :code_challenge, format: { with: CODE_CHALLENGE_FORMAT }

  scope :expired, -> { where(expires_at: ..Time.current) }

  class << self
    # Returns the code, which exists nowhere else, or nil when the browser session that allowed it has ended.
    #
    # The session is looked up again inside the transaction that stores the authorization, which holds the
    # database's write lock from its start. A password change ends sessions and authorizations together, so it
    # lands wholly before this, and nothing is issued, or wholly after, and takes the new authorization with it.
    def issue(session:, code_challenge:)
      transaction do
        if Session.uncached { Session.exists?(session.id) }
          expired.delete_all

          SecureRandom.urlsafe_base64(32).tap do |code|
            create! user: session.user, code_challenge: code_challenge, code_digest: digest(code), expires_at: EXPIRES_IN.from_now
          end
        end
      end
    end

    # The user who consented, or nil. The code is spent by the attempt, whether or not the verifier matches, so one
    # that was seen can't be tried against a second verifier.
    def redeem(code:, code_verifier:)
      authorization = find_by(code_digest: digest(code.to_s))

      if authorization && where(id: authorization.id).delete_all == 1
        authorization.user if authorization.redeemable_with?(code_verifier.to_s)
      end
    end

    # Spends the code and starts the session in one transaction, which holds the database's write lock from its
    # start. A password change therefore lands wholly before, taking the authorization with it, or wholly after,
    # ending the new session with the others. Returns the session, or nil.
    def redeem_for_session(code:, code_verifier:, **session_attributes)
      transaction do
        if user = redeem(code: code, code_verifier: code_verifier)
          # Refused inside the transaction, so that the code stays spent.
          user.sessions.create(**session_attributes).then { |session| session if session.persisted? }
        end
      end
    end

    def digest(code)
      Digest::SHA256.hexdigest(code)
    end
  end

  def redeemable_with?(code_verifier)
    expires_at.future? && user.active? && code_verifier.match?(CODE_VERIFIER_FORMAT) &&
      ActiveSupport::SecurityUtils.secure_compare(challenge_for(code_verifier), code_challenge)
  end

  private
    def challenge_for(code_verifier)
      Base64.urlsafe_encode64(Digest::SHA256.digest(code_verifier), padding: false)
    end
end
