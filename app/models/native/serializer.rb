# The JSON the native apps read, for responses and for live events alike. None of it depends on who's asking, apart
# from a room's name and unread mark, which are the member's own.
module Native::Serializer
  extend self

  def user(user)
    { id: user.id, name: user.name }
  end

  def account(account)
    { name: account.name }
  end

  def room(membership)
    room = membership.room

    {
      id: room.id,
      name: room_name(room, for_user: membership.user),
      kind: room_kind(room),
      unread: membership.unread?,
      updated_at: room.updated_at.utc.iso8601(3)
    }
  end

  def message(message)
    {
      id: message.id,
      client_message_id: message.client_message_id,
      room_id: message.room_id,
      body: { plain_text: message.plain_text_body },
      attachment: (message.attachment? ? { filename: message.attachment.filename.to_s } : nil),
      created_at: message.created_at.utc.iso8601(3),
      updated_at: message.updated_at.utc.iso8601(3),
      creator: user(message.creator)
    }
  end

  def removed_message(message)
    { id: message.id, room_id: message.room_id }
  end

  private
    # As the sidebar names it: a direct room goes by the other people in it.
    def room_name(room, for_user:)
      if room.direct?
        room.users.without(for_user).pluck(:name).to_sentence.presence || for_user.name
      else
        room.name
      end
    end

    def room_kind(room)
      case
      when room.direct? then "direct"
      when room.closed? then "closed"
      else                   "open"
      end
    end
end
