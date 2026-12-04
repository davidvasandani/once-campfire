class Native::RoomsController < Native::BaseController
  # The rooms in the member's sidebar: shared ones by name, then direct ones by recency.
  def index
    memberships = Current.user.memberships.visible

    render json: { rooms: (memberships.with_ordered_room.without_direct_rooms + memberships.with_direct_rooms).map { |membership| Native::Serializer.room(membership) } }
  end
end
