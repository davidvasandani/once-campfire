# Campfire for iOS

A small iPhone app that opens one Campfire server's existing web chat in
`SFSafariViewController`. You enter your server's HTTPS address, for example
`https://chat.example.com`. The app saves that address and shows the server's
own pages, including Cloudflare Access or any other sign-in the server uses.
Campfire features are not rebuilt in native code, and the server needs no
changes.

## What the app does

- **Address prompt**: accepts only `https://` origins. It rejects `http://`,
  usernames or passwords in the address, paths, queries and fragments,
  ports outside 1–65535, host names Safari's WHATWG/IDNA parser refuses,
  IPv4 addresses not written as a dotted quad (`127.1`), empty name labels,
  and input or saved addresses over 2048 bytes. Internationalized names are
  saved in their `xn--` form and shown in Unicode. Error messages are fixed
  text and never repeat what you typed. A refused address that contains `@`
  (so may hold a username or password) is also cleared from the field.
- **Browsing**: a full-screen Safari view at the saved origin. Safari handles
  navigation, sign-in redirects, certificate and offline error pages, file
  pickers, downloads and cookies. The app never sees your credentials or
  cookies.
- **Server screen** (after **Done**): **Open**, or **Retry** with
  "Couldn't load <host>" if the first load failed; **Change server** (its
  prompt has **Cancel**, back to this screen with nothing changed); and
  **Forget server**.
- **Forget server**: also offered on the prompt when the saved address no
  longer validates, so you can reset without connecting elsewhere. It calls
  `SFSafariViewController.DataStore.default.clearWebsiteData` (iOS 16+), then
  removes the saved address. The SDK clears all cookies, local storage and
  cache that *this app's* Safari views have collected, for every site, and
  reports no errors. It does not touch the Safari app, so a page you opened
  with "Open in Safari" stays signed in there.

The only thing the app stores itself is the server origin, in `UserDefaults`
under `campfire.serverOrigin`.

## Limits

- **No push notifications.** Web Push on iOS works only for Home Screen web
  apps, and a Safari view is not one. The app has no notification entitlement
  or background mode and makes no notification claim.
- **Simulator builds only.** There is no signing team, device build, TestFlight
  or App Store setup.
- **No `WKWebView`.** Identity providers often refuse embedded web views, and a
  web view would have a separate cookie store from the sign-in.
- **No link filtering.** Links to other sites open in the same Safari view. Use
  its back button or "Open in Safari".
- **iPhone only.** iOS 18.0 or later.
- Camera capture for attachments needs a physical device. The camera and
  microphone purpose strings exist for Safari's "Take Photo or Video" choice.

## Layout

```text
Campfire/            app sources (SwiftUI, SafariServices)
CampfireTests/       offline unit tests, hosted by the app
CampfireUITests/     launch and server-screen UI tests; opt-in network acceptance test
Campfire.xcodeproj/  committed project and shared scheme "Campfire"
```

The project has one Swift package, pinned to an exact version:
[swift-url](https://github.com/karwa/swift-url) 0.4.2 (product `WebURL`),
a WHATWG URL Standard parser with UTS #46 IDNA. The address prompt uses it to
judge server names the way Safari does, including internationalized names in
Unicode or `xn--` form (`l·l.cat`, `xn--ll-0ea.cat`). `Package.resolved` under
`Campfire.xcodeproj/project.xcworkspace` pins the commit; swift-system is
listed there only because swift-url's manifest names it, and the app does not
link it. The project was generated once with XcodeGen, and only the
`.xcodeproj` is committed. Edit it in Xcode.

## Build and test

Requires Xcode 26 with an iOS 18 or newer Simulator runtime. The verified
commands, device and results are in the homelab feature directory
`specs/vk/9082-build-once-campf/` (`quickstart.md` and `build-record.md`).

Run the UI tests only on a disposable simulator, never on one where you use
Campfire yourself. The launch argument they use overrides only what the app
reads: Connect still saves `https://campfire.invalid` as the app's server,
and the Forget tests delete the saved address and clear all of the app's
Safari sign-ins. Create one for the purpose, for example:

```sh
DEV=$(xcrun simctl create campfire-tests "iPhone 16")   # disposable; delete with simctl delete
```

In short:

```sh
xcodebuild -project Campfire.xcodeproj -scheme Campfire \
  -destination "id=$DEV" -derivedDataPath DerivedData build-for-testing
xcodebuild -project Campfire.xcodeproj -scheme Campfire \
  -destination "id=$DEV" -derivedDataPath DerivedData \
  -only-testing:CampfireTests test-without-building
xcodebuild -project Campfire.xcodeproj -scheme Campfire \
  -destination "id=$DEV" -derivedDataPath DerivedData \
  -only-testing:CampfireUITests/LaunchTests \
  -only-testing:CampfireUITests/ServerScreenFlowTests test-without-building
```

The first build fetches the pinned package from GitHub; after that, the unit,
launch and server-screen tests need no network.
`ServerScreenFlowTests` connects to `https://campfire.invalid`, which RFC 6761
reserves so it never resolves; no server is contacted.

The network acceptance test is opt-in. Without the variable it is skipped, and
a skip means it did not run:

```sh
TEST_RUNNER_CAMPFIRE_ACCEPTANCE_URL=https://chat.example.com \
xcodebuild ... -only-testing:CampfireUITests/SignInPageAcceptanceTests test-without-building
```

Before connecting, the test clears the app's Safari website data through
**Forget server** (using `campfire.invalid`, never contacted), so a simulator
that once signed in still starts signed out. It passes only if the form
controls of a supported sign-in page (Cloudflare Access's "Log in to …" page,
or Campfire's email, password and **Go** form) are read from the web view
within 10 s of **Connect**, using one deadline for both the Safari view and
the page. It fails if the sign-in page comes after the deadline, if Safari
shows its own load error page (DNS, connection or certificate), or if the
page is readable but is not a supported sign-in page (such as an HTTP 502).
A blank or inaccessible page also fails. The test retains a screenshot for
diagnosis. Run it on an English simulator to match the sign-in page controls.

This directory is not used by the Rails app or its CI, and `.dockerignore`
keeps it (including any local `DerivedData` or test results) out of the
Docker image.
