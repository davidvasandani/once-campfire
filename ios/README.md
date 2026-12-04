# Campfire for iOS

A native iPhone client for one Campfire server. You enter your server's HTTPS
address, sign in once through the system browser, and chat in SwiftUI: a list
of your rooms, each room's messages, and a composer. The server needs the
`/native` endpoints added alongside this app (`app/controllers/native/`).

## What the app does

- **Address prompt**: accepts only `https://` origins. It rejects `http://`,
  usernames or passwords in the address, paths, queries and fragments,
  ports outside 1–65535, host names Safari's WHATWG/IDNA parser refuses,
  IPv4 addresses not written as a dotted quad (`127.1`), empty name labels,
  and input or saved addresses over 2048 bytes. Internationalized names are
  saved in their `xn--` form and shown in Unicode. Error messages are fixed
  text and never repeat what you typed. A refused address that contains `@`
  (so may hold a username or password) is also cleared from the field.
- **Sign-in**: the only time a browser appears. The app opens the server's
  `/native/authorization/new` page in `ASWebAuthenticationSession`, which
  shares Safari's cookies. Cloudflare Access and Campfire's own sign-in happen
  there as they do in Safari; if you are already signed in you only tap
  **Allow**. The server then hands the app a single-use code on the
  `campfire://native-authorization` callback, and the app trades it, with a
  PKCE verifier only it holds, for a session of its own. Behind Cloudflare
  Access the callback also carries the person's Access token, encrypted to
  a key the app made for that one sign-in (X25519, HKDF-SHA256, AES-256-GCM),
  so the token itself never appears in a URL. Closing the browser
  returns to the signed-out screen with nothing changed.
- **Rooms**: the rooms you belong to, shared rooms by name and then direct
  messages, with an unread dot. Pull to refresh.
- **Conversation**: the latest messages, older ones on demand, new, edited
  and deleted messages as they happen. Sending shows your text at once and
  replaces it with the stored message; a failed send can be retried and is
  never posted twice. After any reconnection the app fetches what it missed.
  A message with a file shows the file's name; opening files is not built.
- **Account**: who is signed in, **Sign out** (revokes the app's session on
  the server and removes it from the device; the browser stays signed in),
  and **Forget server** (sign out and remove the saved address).
- **Signed-out screen**: **Sign in**, **Change server** (with **Cancel**),
  **Forget server**, and one fixed line saying why you are there (session
  ended, sign-in failed, server unreachable, server too old).

## Credentials

- The session token, and the Cloudflare Access token when the server is
  behind Access, are stored in Keychain only: one generic-password item per
  server origin, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, not
  synchronized. `UserDefaults` holds only the server origin
  (`campfire.serverOrigin`).
- Requests carry `Authorization: Bearer <session>`. Behind Access they also
  carry the person's own Access token as `cf-access-token` and as the
  `CF_Authorization` cookie, so Access decides every request and the live
  connection at the edge. No Access bypass or shared secret exists.
- The network session has no cookie jar, cache or credential storage and
  never follows a redirect, so credentials go to the selected server only.
- A 401 from the server, or a redirect or bare 401/403 from Access, ends the
  session: the credential is deleted and you are asked to sign in again. With
  Access that happens when its session lapses (30 days at chat.teemay.org).
- Losing a room's membership ends that room: the server answers 404 and
  refuses the live subscription, and the app clears the room's messages and
  drops it from the list.
- The callback scheme is captured by the authentication session and is not
  registered in `Info.plist`.

## Limits

- **Text only.** Attachments, boosts, mentions, search, typing indicators,
  room and account management stay in the web client.
- **No push notifications**, no background modes.
- **iPhone only.** iOS 18.0 or later.
- Edits and deletions made while the app was disconnected are corrected on
  reconnection for the latest page of the room; older pages are corrected
  the next time the room is opened.
- A send is retried under the same id and the server answers with the
  message it already made. If that message was deleted in between, the retry
  posts it again.

## Layout

```text
Campfire/            app sources (SwiftUI, AuthenticationServices, Security, CryptoKit)
CampfireTests/       offline unit tests, hosted by the app, with stub HTTP and WebSocket transports
CampfireUITests/     launch and signed-out UI tests; opt-in end-to-end test
Campfire.xcodeproj/  committed project and shared scheme "Campfire"
```

The project has one Swift package, pinned to an exact version:
[swift-url](https://github.com/karwa/swift-url) 0.4.2 (product `WebURL`),
a WHATWG URL Standard parser with UTS #46 IDNA, used by the address prompt.
Files are listed explicitly in `project.pbxproj`; add new ones in Xcode.

## Build and test

Requires Xcode 26 with an iOS 18 or newer Simulator runtime. Run the UI tests
only on a disposable simulator: they save and forget server addresses.

```sh
DEV=$(xcrun simctl create campfire-tests "iPhone 16")
xcodebuild -project Campfire.xcodeproj -scheme Campfire \
  -destination "id=$DEV" -derivedDataPath DerivedData build-for-testing
xcodebuild -project Campfire.xcodeproj -scheme Campfire \
  -destination "id=$DEV" -derivedDataPath DerivedData \
  -only-testing:CampfireTests test-without-building
xcodebuild -project Campfire.xcodeproj -scheme Campfire \
  -destination "id=$DEV" -derivedDataPath DerivedData \
  -only-testing:CampfireUITests/LaunchTests \
  -only-testing:CampfireUITests/SignedOutFlowTests test-without-building
```

The first build fetches the pinned package from GitHub; after that these
tests need no network. `SignedOutFlowTests` connects to
`https://campfire.invalid`, which RFC 6761 reserves so it never resolves.

### End to end

`NativeChatEndToEndTests` drives the real flow against a real server: browser
sign-in (cancelled once first), consent, room list, a message sent and seen
by another client, that client's reply arriving live, relaunch, and sign-out.
It is opt-in. Without the variables it is skipped, and a skip means it did
not run. Use a disposable server with a member, a room and a bot in the room:

```sh
TEST_RUNNER_CAMPFIRE_E2E_URL=https://127.0.0.1:8443 \
TEST_RUNNER_CAMPFIRE_E2E_EMAIL=ann@example.com \
TEST_RUNNER_CAMPFIRE_E2E_PASSWORD=… \
TEST_RUNNER_CAMPFIRE_E2E_ROOM='All Talk' \
TEST_RUNNER_CAMPFIRE_E2E_BOT_URL=https://127.0.0.1:8443/rooms/<id>/<bot key>/messages \
xcodebuild … -only-testing:CampfireUITests/NativeChatEndToEndTests test-without-building
```

For a server on a private certificate authority, trust it in the simulator
first: `xcrun simctl keychain $DEV add-root-cert root.crt`. With
`TEST_RUNNER_CAMPFIRE_E2E_CATCH_UP=1` the test also sends
`restart the server now <stamp>` and waits for three messages,
`catch-up <stamp> 1` to `catch-up <stamp> 3`, which you add while the server
is stopped; each must show once after the app reconnects. It cannot pass Cloudflare Access, which needs a
person's sign-in.

This directory is not used by the Rails app or its CI, and `.dockerignore`
keeps it out of the Docker image.
