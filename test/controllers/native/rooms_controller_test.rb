require "test_helper"

class Native::RoomsControllerTest < ActionDispatch::IntegrationTest
  test "index lists the member's rooms, shared by name and then direct" do
    get native_rooms_url, headers: native_headers(sessions(:david_safari))

    assert_response :success
    rooms = response.parsed_body["rooms"]
    visible = users(:david).memberships.visible

    assert_equal visible.count, rooms.size
    assert_equal visible.pluck(:room_id).sort, rooms.pluck("id").sort

    shared, direct = rooms.partition { |room| room["kind"] != "direct" }
    assert_equal shared + direct, rooms
    assert_equal shared.pluck("name").sort_by(&:downcase), shared.pluck("name")
    assert_includes shared, room_json(rooms(:designers), "Designers", "closed")
    assert_includes shared.pluck("kind"), "open"
    assert_includes direct.pluck("name"), "Jason"
  end

  test "index leaves out rooms the user isn't in" do
    rooms(:designers).memberships.revoke_from users(:david)

    get native_rooms_url, headers: native_headers

    assert_not_includes response.parsed_body["rooms"].pluck("id"), rooms(:designers).id
  end

  test "index marks unread rooms" do
    memberships(:david_designers).update! unread_at: Time.current

    get native_rooms_url, headers: native_headers

    assert response.parsed_body["rooms"].find { |room| room["id"] == rooms(:designers).id }["unread"]
  end

  test "index requires a session" do
    get native_rooms_url

    assert_response :unauthorized
  end

  private
    def room_json(room, name, kind)
      { "id" => room.id, "name" => name, "kind" => kind, "unread" => false, "updated_at" => room.updated_at.utc.iso8601(3) }
    end
end
