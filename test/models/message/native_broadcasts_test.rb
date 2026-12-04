require "test_helper"

class Message::NativeBroadcastsTest < ActionDispatch::IntegrationTest
  include ActionCable::TestHelper

  setup do
    @room = rooms(:designers)
    @stream = NativeRoomChannel.broadcasting_for(@room)
    sign_in :david
  end

  test "a message from the web composer reaches the apps" do
    post room_messages_url(@room, format: :turbo_stream), params: { message: { body: "from the web", client_message_id: "web-1" } }

    event = broadcasts(@stream).sole.then { |payload| ActiveSupport::JSON.decode(payload) }
    message = @room.messages.ordered.last

    assert_equal "created", event["event"]
    assert_equal Native::Serializer.message(message).as_json, event["message"]
    assert_equal "from the web", event["message"]["body"]["plain_text"]
  end

  test "an edit reaches the apps" do
    message = @room.messages.where(creator: users(:david)).first

    put room_message_url(@room, message), params: { message: { body: "edited" } }

    event = ActiveSupport::JSON.decode(broadcasts(@stream).sole)
    assert_equal "updated", event["event"]
    assert_equal message.id, event["message"]["id"]
    assert_equal "edited", event["message"]["body"]["plain_text"]
  end

  test "a removal reaches the apps" do
    message = @room.messages.where(creator: users(:david)).first

    delete room_message_url(@room, message, format: :turbo_stream)

    event = ActiveSupport::JSON.decode(broadcasts(@stream).sole)
    assert_equal({ "event" => "removed", "message" => { "id" => message.id, "room_id" => @room.id } }, event)
  end

  test "a bot's message reaches the apps" do
    bot_room = rooms(:bender_and_kevin)
    reset! # A browser session is looked for before a bot key.

    post room_bot_messages_url(bot_room, users(:bender).bot_key), params: +"beep"

    event = ActiveSupport::JSON.decode(broadcasts(NativeRoomChannel.broadcasting_for(bot_room)).sole)
    assert_equal "beep", event["message"]["body"]["plain_text"]
  end
end
