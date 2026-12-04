# A native send first looks for a message its sender already made under the same client_message_id, inside the
# transaction that would insert it. Without an index that lookup walks the sender's messages in the room while
# holding the database's write lock.
class AddClientMessageIdLookupIndexToMessages < ActiveRecord::Migration[8.1]
  def change
    add_index :messages, %i[ room_id creator_id client_message_id ], name: "index_messages_on_room_creator_and_client_message_id"
  end
end
