# A room's messages as structured events, for the native apps. The browser's stream of the same room carries
# rendered HTML (RoomMessagesChannel). Membership is checked when the subscription is made, as for every RoomChannel,
# and revoking a membership closes the member's connections, so the next subscription is the one that's refused.
class NativeRoomChannel < RoomChannel
end
