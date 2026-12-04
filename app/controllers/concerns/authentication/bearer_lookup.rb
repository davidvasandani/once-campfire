# A native app presents its session's token itself, where a browser presents the signed cookie.
module Authentication::BearerLookup
  BEARER_FORMAT = /\ABearer ([A-Za-z0-9]{16,128})\z/

  def find_session_by_bearer
    if token = request.authorization.to_s[BEARER_FORMAT, 1]
      Session.find_by(token: token)
    end
  end
end
