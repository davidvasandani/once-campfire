require "test_helper"

class NativeRoomChannelTest < ActionCable::Channel::TestCase
  setup do
    @room = rooms(:designers)
  end

  test "a member may subscribe to a room's events" do
    stub_connection current_user: users(:kevin)

    subscribe room_id: @room.id

    assert subscription.confirmed?
    assert_has_stream_for @room
  end

  test "someone who isn't a member may not" do
    stub_connection current_user: users(:bender)

    subscribe room_id: @room.id

    assert subscription.rejected?
  end

  test "a revoked member may not subscribe again" do
    stub_connection current_user: users(:kevin)
    @room.memberships.revoke_from users(:kevin)

    subscribe room_id: @room.id

    assert subscription.rejected?
  end

  test "its stream is not the browsers' stream" do
    assert_not_equal RoomChannel.broadcasting_for(@room), NativeRoomChannel.broadcasting_for(@room)
  end
end
