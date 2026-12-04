class Native::SessionsController < Native::BaseController
  skip_before_action :require_native_session, only: :create
  rate_limit to: 10, within: 3.minutes, only: :create, with: -> { render_error :too_many_requests, :too_many_requests }

  def show
    render json: identity
  end

  # Trades the code from the browser handoff, and the verifier only the app that started it holds, for a session.
  def create
    if user = Native::Authorization.redeem(code: params.require(:code), code_verifier: params.require(:code_verifier))
      Current.session = user.sessions.create!(user_agent: request.user_agent, ip_address: request.remote_ip)
      render json: identity.merge(token: Current.session.token), status: :created
    else
      render_error :invalid_grant, :unauthorized
    end
  rescue ActiveRecord::RecordInvalid
    render_error :invalid_grant, :unauthorized
  end

  # Ends this app's session only. The browser's is its own.
  def destroy
    Current.session.destroy!
    disconnect_remote_connections
    head :no_content
  end

  private
    def identity
      { user: Native::Serializer.user(Current.user), account: Native::Serializer.account(Current.account) }
    end

    def disconnect_remote_connections
      Current.user.reset_remote_connections
    rescue => error
      Rails.logger.warn "Could not disconnect remote connections on sign out: #{error.class}"
    end
end
