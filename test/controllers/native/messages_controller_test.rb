require "test_helper"

class Native::MessagesControllerTest < ActionDispatch::IntegrationTest
  include ActionCable::TestHelper

  setup do
    @room = rooms(:designers)
    @client_message_id = "5b0c1d2e-0000-4000-8000-000000000001"
  end

  test "index returns the latest page, oldest first" do
    get native_room_messages_url(@room), headers: native_headers

    assert_response :success
    messages = response.parsed_body["messages"]
    expected = @room.messages.ordered.last(Message::PAGE_SIZE)

    assert_equal expected.pluck(:id), messages.pluck("id")
    message = expected.last
    assert_equal({
      "id" => message.id, "client_message_id" => message.client_message_id, "room_id" => @room.id,
      "body" => { "plain_text" => message.plain_text_body }, "attachment" => nil,
      "created_at" => message.created_at.utc.iso8601(3), "updated_at" => message.updated_at.utc.iso8601(3),
      "creator" => { "id" => message.creator.id, "name" => message.creator.name }
    }, messages.last)
  end

  test "index pages before and after a message" do
    ordered = @room.messages.ordered.to_a
    anchor = ordered[ordered.size / 2]

    get native_room_messages_url(@room, before: anchor.id), headers: native_headers
    assert_equal ordered.select { |m| m.created_at < anchor.created_at }.last(Message::PAGE_SIZE).pluck(:id), response.parsed_body["messages"].pluck("id")

    get native_room_messages_url(@room, after: anchor.id), headers: native_headers
    assert_equal ordered.select { |m| m.created_at > anchor.created_at }.first(Message::PAGE_SIZE).pluck(:id), response.parsed_body["messages"].pluck("id")
  end

  test "messages made in the same instant are not lost between pages" do
    room = rooms(:watercooler)
    room.messages.destroy_all
    at = Time.zone.parse("2026-12-04 10:00:00")
    messages = 5.times.map { |i| room.messages.create!(creator: users(:david), body: "tie #{i}", client_message_id: "tie-#{i}-0000", created_at: at) }.sort_by(&:id)

    get native_room_messages_url(room, after: messages[1].id), headers: native_headers
    assert_equal messages[2..].pluck(:id), response.parsed_body["messages"].pluck("id")

    get native_room_messages_url(room, before: messages[3].id), headers: native_headers
    assert_equal messages[..2].pluck(:id), response.parsed_body["messages"].pluck("id")

    get native_room_messages_url(room), headers: native_headers
    assert_equal messages.pluck(:id), response.parsed_body["messages"].pluck("id")
  end

  test "index after the newest message is empty" do
    get native_room_messages_url(@room, after: @room.messages.ordered.last.id), headers: native_headers

    assert_equal [], response.parsed_body["messages"]
  end

  test "index from a message that's gone, or another room's, is not found" do
    get native_room_messages_url(@room, after: Message.where.not(room: @room).first.id), headers: native_headers

    assert_response :not_found
    assert_equal "message_not_found", response.parsed_body["error"]
  end

  test "index refuses a cursor that isn't one message id" do
    id = @room.messages.first.id

    [ { after: [ id ] }, { before: [ id, id ] }, { after: { id: id } }, { before: "abc" } ].each do |params|
      get native_room_messages_url(@room, params), headers: native_headers

      assert_response :bad_request
      assert_equal "invalid_request", response.parsed_body["error"]
    end
  end

  test "index names an attachment" do
    message = @room.messages.create_with_attachment!(creator: users(:jason), attachment: fixture_file_upload("moon.jpg", "image/jpeg"))

    get native_room_messages_url(@room), headers: native_headers

    assert_equal({ "filename" => "moon.jpg" }, response.parsed_body["messages"].find { |m| m["id"] == message.id }["attachment"])
  end

  test "index and create refuse a room the user isn't in" do
    room = rooms(:david_and_jason)

    get native_room_messages_url(room), headers: native_headers(kevin_session)
    assert_response :not_found
    assert_equal "room_not_found", response.parsed_body["error"]

    assert_no_difference -> { Message.count } do
      post native_room_messages_url(room), params: { message: { body: "hi" } }, as: :json, headers: native_headers(kevin_session)
    end
    assert_response :not_found
  end

  test "a revoked member loses the room's history at once" do
    get native_room_messages_url(@room), headers: native_headers(kevin_session)
    assert_response :success

    @room.memberships.revoke_from users(:kevin)

    get native_room_messages_url(@room), headers: native_headers(kevin_session)
    assert_response :not_found
  end

  test "index and create require a session" do
    get native_room_messages_url(@room)
    assert_response :unauthorized

    post native_room_messages_url(@room), params: { message: { body: "hi" } }, as: :json
    assert_response :unauthorized
  end

  test "create posts the text literally and tells browsers and apps" do
    text = "1 < 2 & <script>alert(1)</script>\nsecond line"

    assert_broadcasts(NativeRoomChannel.broadcasting_for(@room), 1) do
      assert_turbo_stream_broadcasts [ @room, :messages ], count: 1 do
        post native_room_messages_url(@room), params: { message: { body: text, client_message_id: @client_message_id } }, as: :json, headers: native_headers
      end
    end

    assert_response :created
    message = @room.messages.ordered.last
    assert_equal users(:david), message.creator
    assert_equal @client_message_id, message.client_message_id
    assert_equal "1 &lt; 2 &amp; &lt;script&gt;alert(1)&lt;/script&gt;<br>second line", message.body.body.to_html
    assert_equal message.id, response.parsed_body["id"]
    assert_equal "1 < 2 & <script>alert(1)</script>\nsecond line", response.parsed_body["body"]["plain_text"]
  end

  test "create broadcasts the same markup to browsers as the web composer does" do
    native = capture_turbo_stream_broadcasts([ @room, :messages ]) do
      post native_room_messages_url(@room), params: { message: { body: "same", client_message_id: @client_message_id } }, as: :json, headers: native_headers
    end.select { |stream| stream["action"] == "append" }.last
    native_message = @room.messages.find_by!(client_message_id: @client_message_id)

    sign_in :david
    web = capture_turbo_stream_broadcasts([ @room, :messages ]) do
      post room_messages_url(@room, format: :turbo_stream), params: { message: { body: "same", client_message_id: "web-client-id" } }
    end.select { |stream| stream["action"] == "append" }.last
    web_message = @room.messages.find_by!(client_message_id: "web-client-id")

    assert_equal "append", native["action"]
    assert_equal normalized(web.to_html, web_message), normalized(native.to_html, native_message)
  end

  test "create with a client_message_id already used returns the first message" do
    post native_room_messages_url(@room), params: { message: { body: "once", client_message_id: @client_message_id } }, as: :json, headers: native_headers
    first = response.parsed_body

    assert_no_difference -> { Message.count } do
      assert_broadcasts(NativeRoomChannel.broadcasting_for(@room), 0) do
        post native_room_messages_url(@room), params: { message: { body: "once", client_message_id: @client_message_id } }, as: :json, headers: native_headers
      end
    end

    assert_response :success
    assert_equal first, response.parsed_body
  end

  test "the lookup and the insert of a send share one transaction" do
    in_transaction = nil
    Message.any_instance.stubs(:process_attachment).with { in_transaction = Message.connection.transaction_open?; true }
    existing_checked_in_transaction = nil
    Native::MessagesController.any_instance.stubs(:existing_message).with { existing_checked_in_transaction = Message.connection.open_transactions; true }.returns(nil)

    post native_room_messages_url(@room), params: { message: { body: "atomic", client_message_id: @client_message_id } }, as: :json, headers: native_headers

    assert_response :created
    assert in_transaction
    assert_operator existing_checked_in_transaction, :>=, 1
  end

  test "a message that's saved is answered as saved even when telling the room fails" do
    Message.any_instance.stubs(:broadcast_create).raises(Redis::CannotConnectError)

    assert_difference -> { Message.count }, +1 do
      post native_room_messages_url(@room), params: { message: { body: "saved anyway", client_message_id: @client_message_id } }, as: :json, headers: native_headers
    end

    assert_response :created
    assert_equal "saved anyway", response.parsed_body["body"]["plain_text"]
  end

  test "another member's client_message_id isn't theirs to reuse" do
    post native_room_messages_url(@room), params: { message: { body: "mine", client_message_id: @client_message_id } }, as: :json, headers: native_headers

    assert_difference -> { Message.count }, +1 do
      post native_room_messages_url(@room), params: { message: { body: "also mine", client_message_id: @client_message_id } }, as: :json, headers: native_headers(kevin_session)
    end
    assert_response :created
  end

  test "create refuses an empty or oversized body and a malformed client_message_id" do
    [ { body: "" }, { body: "   " }, { body: "x" * 10_001 }, { body: 12345 }, { body: "ok", client_message_id: "bad id!" },
      { body: "ok", client_message_id: 1234567890 }, { body: "ok", client_message_id: true }, { body: "ok", client_message_id: false },
      { body: "ok", client_message_id: "" }, { body: "ok", client_message_id: [ "5b0c1d2e-0000-4000-8000-000000000001" ] },
      { body: "ok", client_message_id: { id: "5b0c1d2e-0000-4000-8000-000000000001" } } ].each do |message|
      assert_no_difference -> { Message.count } do
        post native_room_messages_url(@room), params: { message: message }, as: :json, headers: native_headers
      end
      assert_response :unprocessable_content
      assert_equal "invalid_message", response.parsed_body["error"]
    end

    [ {}, { message: "text" }, { message: [ "list" ] }, { message: 5 } ].each do |params|
      post native_room_messages_url(@room), params: params, as: :json, headers: native_headers
      assert_response :bad_request
      assert_equal "invalid_request", response.parsed_body["error"]
    end
  end

  test "create in a direct room delivers the bot's webhook" do
    room = rooms(:bender_and_kevin)

    assert_enqueued_jobs 1, only: Bot::WebhookJob do
      post native_room_messages_url(room), params: { message: { body: "hello bot" } }, as: :json, headers: native_headers(kevin_session)
    end
  end

  private
    def kevin_session
      @kevin_session ||= users(:kevin).sessions.create!
    end

    def normalized(html, message)
      html.gsub(message.id.to_s, "ID").gsub(message.client_message_id, "CLIENT").gsub(/\d{10,}/, "TIME").gsub(/datetime="[^"]+"/, "")
    end
end
