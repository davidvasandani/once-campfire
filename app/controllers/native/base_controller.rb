# JSON for the native apps. A request names its session with a bearer token rather than the browser's cookie, so
# there's no ambient credential for another site to ride on, and none of the browser machinery applies.
class Native::BaseController < ActionController::API
  include Authentication::BearerLookup, BlockBannedRequests, SetCurrentRequest

  before_action :require_native_session

  rescue_from ActionController::ParameterMissing, ActionController::BadRequest do
    render_error :invalid_request, :bad_request
  end

  private
    def require_native_session
      if (session = find_session_by_bearer) && session.user.active?
        session.resume user_agent: request.user_agent, ip_address: request.remote_ip
        Current.session = session
      else
        render_error :unauthorized, :unauthorized
      end
    end

    def set_room
      @membership = Current.user.memberships.includes(:room).find_by(room_id: params[:room_id])

      if @membership
        @room = @membership.room
      else
        render_error :room_not_found, :not_found
      end
    end

    def render_error(code, status)
      render json: { error: code }, status: status
    end
end
