# MIRA: Flutter app (Android + iOS)

The phone app for MIRA, a B2B knitwear trade chat for Tiruppur. It uses the same server as the web app
(`server/`, deployed at https://mira.example.com), with the same REST API, the same chat API (MIRA's own chat:
REST + Server-Sent Events, no chat SDK) and the same message types (`RC:TxtMsg`, `CC:Card`, `CC:Hint`,
`CC:Reply`, `CC:Voice`, `CC:Call`).

## Run

```bash
cd mobile
flutter pub get
flutter run                                                    # deployed server (default API_BASE)
flutter run --dart-define=API_BASE=https://mira.example.com
flutter run --dart-define=API_BASE=http://10.0.2.2:8787        # local server, from the Android emulator
flutter run --dart-define=API_BASE=http://localhost:8787       # local server, from the iOS simulator
```

Demo accounts (OTP `123456`): buyer Amit `9000000001`; sellers Lakshmi `9000000002`, Sree `9000000003`
and Ravi `9000000004`. Or tap **Explore as a demo business** on the sign-in screen. The production
database is shared, so create only demo data.

## Build

```bash
flutter build apk --debug --target-platform android-arm64   # arm64 only: smaller, enough for emulators and phones
flutter build apk --release                                  # signed with debug keys (see android/app/build.gradle.kts)
flutter build ios --simulator --no-codesign
flutter build ios --release --no-codesign                    # then sign in Xcode
```

Build machine notes:

- **Android.** Flutter 3.50 needs AGP 9.1.1 or later. `settings.gradle.kts` pins AGP 9.1.1 with the
  Gradle 9.3.1 wrapper, which were already cached on our build machine. Flutter prints a warning and
  suggests AGP 9.3.1 with Gradle 9.5; both combinations work. The app uses the installed
  NDK 27.1.12297006. The root `build.gradle.kts` forces plugin modules onto the same NDK, because the
  `jni` plugin otherwise pins NDK 28.2 and AGP would download it (about 2 GB). The first build downloads
  about 2 GB of Gradle dependencies, and build output grows to about 1.5 GB. Allow at least 4 GB free.
- **iOS.** Run `pod install` with a UTF-8 locale:
  `cd ios && LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 pod install`. The deployment target is iOS 15.0. The chat SDK
  the app used before had no arm64 simulator slice, so simulator builds ran under Rosetta (x86_64); with it
  removed that should no longer be needed (not rebuilt yet). `ios/Podfile.lock` still lists its pods until the
  next `pod install`.

## Chat

Chat runs on MIRA's own server; the app has no chat SDK. Everything is in `lib/chat/chat_engine.dart` (with the
SSE parser in `lib/chat/sse.dart`), and everything else talks to that engine. It is the same port as
`web/src/chat/engine.ts`. Every request carries the app's session token (`Authorization: Bearer …`); `/api/me`
answers `chat: {mode: "local"}` and there are no chat credentials.

| What | How |
| --- | --- |
| Live messages | `GET /api/chat/stream` (Server-Sent Events): `ready`, `message` (a wire message), `typing`, and a `: ping` comment every 25 s. `call` events are for the web call layer and ignored here |
| Connection | One stream per session, opened by `AppServices.ensureChat()`. A dropped stream is reopened after 1, 2, 4, 8, 15, then every 30 s; 60 s without a ping counts as dropped; `ChatEngine.resume()` reopens it when the app returns to the foreground (`ShellScreen`). After a gap `ChatEngine.reconnects` fires and the open chat and the inbox load what they missed. Sign-out closes the stream and clears the engine |
| Send | `POST /api/chat/send` `{channelType, targetId, type, content}`. Text is `RC:TxtMsg` with `{content: text}`; cards, replies and voice notes send their payload as the content. `422 {blocked: true}` = moderation stopped it ("Not delivered") |
| Own messages | A send is answered with its id and also arrives on the stream: the engine delivers each id once |
| Channels | Mira = direct `mira`; deals = group `channelId`; MIRA Updates = system `mira_updates` |
| History | `GET /api/chat/history?channelType=&targetId=&before=&limit=30`, oldest → newest |
| Inbox unread and previews | `GET /api/chat/channels` |
| Typing | `typing` stream events to receive; `POST /api/chat/typing` to send (at most once in 4 s per channel) |
| Read state | `POST /api/chat/read` |
| Translation | `POST /api/translate` (`lib/chat/translator.dart`), as on the web |

After each send the app notifies the server (`/api/mira/turn`, `/api/deals/:id/inbound`,
`/api/deals/:id/chip`), exactly as the web app does.

## Languages

There are 10 UI languages in `assets/i18n/<code>.json`: en, ta, hi, te, kn, ml, bn, or, mr and gu.
Strings are flattened to dotted keys and fall back to English. `{placeholders}`, ₹ amounts, numbers,
MIRA/Mira/GST/OTP/GSM and size codes stay untranslated. `test/i18n_locales_test.dart` checks
that every file has every key, the same placeholders, and no leftover English. Trust badges arrive from
the server in English and are mapped to `badge.*` keys (`badgeKey` in `lib/cards/format.dart`).

Indic text uses the platform fonts: Noto on Android, Sangam/Kohinoor on iOS. They are listed in
`AppFonts`' fallback chain, so no font files are bundled. Latin text uses Figtree and Bricolage
Grotesque through `google_fonts`.

## Layout

```
lib/
  api/        HTTP client (API_BASE) and lenient JSON helpers
  session/    token, user, business, chat mode (shared_preferences)
  chat/       chat engine (REST + SSE on /api/chat), per-channel controller, translator (/api/translate)
  i18n/       asset string tables, English fallback, {placeholder} filling, language list
  theme/      design tokens (white base, teal #1F8C73, brand #3DB394, navy #13203B)
  cards/      typed card payloads and formatting
  goods/      Goods quantities and dates, record kinds, request bodies for the recording forms (no widgets)
  call/       web call layer in a hidden WebView, call bridge, call line in chats
  widgets/    brand marks, shared UI, chat view, cards, Goods form fields
  screens/    login, language, onboarding, shell, home, Mira, results, inbox, deal, orders, profile, updates,
              Goods (tab, record, recording forms and pickers)
tool/         port_strings.mjs (copies web strings into assets/i18n), gen_icons.sh
```

## Checks

```bash
flutter analyze
flutter test                                                          # offline: unit, widget and screen-sweep tests
flutter test integration_test/live_smoke_test.dart -d <simulator>     # live: login → chat connect → screens
flutter test test_render/screens_render_test.dart --update-goldens    # live, offscreen screenshots
```

`test/screen_sweep_test.dart` renders the main screens (including every Goods recording form) with recorded API data (`test/fixtures/api.json`) on a
360 × 640 phone in English and Tamil at text 1.0 and 1.3, with real fonts, and fails on any layout overflow,
tap target under 44 × 44 or unlabelled tap target. Refresh the fixtures from the dev server when the API changes.

`test_render/` signs in as Amit and renders the real screens offscreen for all 10 languages. It writes
PNGs to `screenshots/render/`. It uses macOS system fonts for Indic scripts and a read-only HTTP client:
nothing is written to the shared demo account, and the language switch stays on the device. Chat screens are
not opened in that run; the chat cards are drawn from sample payloads.

## Features (2 Dec 2026)

- **Chats**: Mira (cards, chips), deal chats (offers, orders, Mira's private tips, translation with Show
  original / Retry), MIRA Updates. Moderation: a blocked word never leaves the phone ("Not delivered"), a mask
  word is sent as `***` (`lib/chat/moderation.dart`, kept identical to `shared/moderation.ts` by a test).
- **Voice notes**: record in the composer (mic when the box is empty), upload + transcription at
  `/api/voice/stt`, `CC:Voice` with transcript; play / pause in the bubble.
- **Calls**: voice and video through the web call layer (see Calls).
- **Deal actions**: rating card after an order closes, request a sample, report a problem / Trade Desk,
  view the seller's store.
- **Storefront** and **Compare** (side by side, best value per row).
- **Goods** (for businesses with the supply-chain feature): out with others, coming in (confirm records),
  in my unit, and **Record**: send for work, got back from work (with the balance and "anything else
  coming?"), received for work, buy, sell, return to supplier, give / lend a sample, buyer returned, collect,
  move between places. Short stock offers the owner "Record anyway" with a reason; after a save the tab offers
  Undo while the server allows it. Same endpoints and wording as the web forms (`goods/record_body.dart`,
  tested in `test/goods_recording_test.dart`).
- App icon and splash (`tool/gen_icons.sh`, `tool/flutter_native_splash.yaml`).

## Known limitations

- Goods on the web only: made here, stock corrections (count, regrade, write off), fire / theft / flood,
  disputes, the size × colour grid, DC photos, reports and bills. Records are saved online (no offline queue).
- Mira's replies, listing titles and the results recommendation note come from the server, in the
  server's language and wording.
- Translation uses only the server (`POST /api/translate`, 15 s limit). An unchanged answer for an Indic-script message counts as
  "Couldn't translate · Retry"; Latin text that comes back unchanged is shown as is.
- Chat on a closed or suspended app: there is no chat push. Messages sent meanwhile are in the inbox and the
  chat when the app is opened again (the live stream reconnects and the screens reload).
- The move from the chat SDK to MIRA's own chat API (14 Dec 2026) is covered by unit tests only
  (`test/chat_engine_test.dart`); it has not yet been run on a device against a live server.
- Calls on a closed app need push credentials first (see Calls → "When the app is closed"); until they are set,
  calls ring only while the app is open.
- Not ported: voice onboarding, the Trade Desk console.
- No signed release build yet (needs a keystore and Apple signing).

## Calls

Voice and video calls run the web app's call layer inside the app: the page does the WebRTC call itself and gets
its signalling over its own connection to the MIRA server. The Flutter chat engine takes no part in calls. (The
test notes below are from before the move to MIRA's own chat and calls.)

- `lib/call/call_bridge.dart` keeps a hidden WebView on `$WEB_BASE/embed/call` (`web/src/call/embed.tsx`) while
  signed in. The page signs in with the app's session token, connects to the server and draws
  the call screens; `lib/call/call_layer.dart` shows the WebView full screen only while a call is on.
- Deal chat header: voice and video buttons (`deal_screen.dart`). After the callee accepts, the app opens that
  deal chat. `CC:Call` lines ("Voice call · 2:31", "Call declined") show in chats and inbox previews.
- Permissions: microphone and camera (Android manifest, iOS Info.plist, `permission_handler` asks at the first
  call). `compileSdk` is 37 because `permission_handler` 13 needs it. Requests go one at a time and are skipped
  when already granted: a ringing call and the page's answer both ask, and the OS refuses a second request while
  one is open (iOS `ERROR_ALREADY_REQUESTING_PERMISSIONS`, which left an answered call at "connecting").
- `WEB_BASE` defaults to `API_BASE`. The page needs https or localhost for the microphone: for a local server use
  `adb reverse tcp:5173 tcp:5173 && adb reverse tcp:8787 tcp:8787` and
  `--dart-define=API_BASE=http://localhost:8787 --dart-define=WEB_BASE=http://localhost:5173`. Debug builds allow
  http to localhost / 10.0.2.2 (`android/app/src/debug/res/xml/network_security_config.xml`).
- `/embed/call` is deployed (merged to `main` on 1 Dec 2026 and checked on production with a real call).
- Tested 1 Dec 2026 (Android emulator ↔ web): phone → web voice (phone hangs up), web → phone voice (web hangs
  up), phone video both ways (both cameras live), decline, accept while on Home (opens the deal), voice → video
  switch, Back during a call (call stays).
- Tested 2 Dec 2026 with `integration_test/call_live_test.dart` + `scripts/call-answer.mjs` (Lakshmi on the web):
  phone → web and web → phone voice, each rang, connected and ended, on the iOS 26.3 simulator (iPhone 17 Pro)
  and the Android emulator. Video was not run on iOS (the simulator has no camera).

### When the app is closed

The caller's call layer asks the server to ring the callee's phones (`POST /api/calls/ring`,
`web/src/call/ringPush.ts`); the server pushes to every registered device (`server/src/push/`), and the phone shows
its own incoming-call screen: Android a full-screen call notification, iOS CallKit (`flutter_callkit_incoming`).
On Answer the app opens, its call layer connects, and the waiting call is answered by itself
(`CallBridge.acceptWhenRinging`). This relies on the call still ringing on the page when it connects some seconds
after the call was placed. When the call is answered elsewhere or ends, `POST /api/calls/cancel` takes
the Android screen away (iOS gets no cancel pushes: it must show a call for every VoIP push; its screen times out).
The phone registers its push token after sign-in (`POST /api/devices`) and removes it on sign-out
(`lib/call/call_push.dart`).

To switch it on (owner):
1. **Android:** create a Firebase project with an Android app `ai.mira.app`. Build with
   `--dart-define=FIREBASE_API_KEY=… --dart-define=FIREBASE_APP_ID=… --dart-define=FIREBASE_SENDER_ID=…
   --dart-define=FIREBASE_PROJECT_ID=…` (no `google-services.json` needed) and put the service-account JSON in the
   server's `FCM_SERVICE_ACCOUNT`.
2. **iOS:** in Xcode add the Push Notifications capability (Background Modes → Voice over IP is already in
   Info.plist), create an APNs auth key, and set `APNS_KEY`, `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_BUNDLE_ID` on the
   server. VoIP pushes reach only signed builds on a real iPhone (not the simulator).

Tested 2 Dec 2026 on the Android emulator (`integration_test/call_live_test.dart` "closed app"): the call layer
offline, Lakshmi dials from the web, the push payload shows the call notification, Answer → the app connects and
the call is answered (incoming → connecting → active → ended). FCM delivery itself was not run (no Firebase project
yet). On iOS the app builds with the PushKit and CallKit code; the CallKit screen was not checked on the simulator.

## Device test (1 Dec 2026, Android emulator Pixel 7 + iOS 26.3 simulator, local dev server)

Android, tapped through as Amit with Lakshmi on the web app: sign-in, Home, Mira request → results card,
open a deal, receive a live Tamil message (translated), send a reply (arrives on the web), Make an offer →
accepted on the other side → order card → Mark advance paid → next step, Chats / Orders / Profile tabs,
switch to Tamil and back. iOS: `integration_test/live_smoke_test.dart` passes (connect, history, every screen)
and `flutter run` renders the app.

Fixed during the test:
- **Chat dead after leaving with Back.** The chat SDK used at the time had a native engine bound to the first
  Flutter engine; Back on the root screen closed the activity, the process lived on, and the next launch's
  Flutter engine never got its callbacks. The SDK is gone, the behaviour is kept: Back on a tab goes to
  Home, Back on Home sends the app to the background (`ShellScreen` → `MainActivity` "moveToBack"), and a
  closed activity ends the process (`MainActivity.onDestroy`). Checked: Back → resume, 60 s in background →
  resume, swipe away → relaunch.
- **Translation hung or claimed success.** `/api/translate` had no time limit and an unchanged answer (the
  server's fallback when every model fails) was shown as translated. Now 15 s limit, unchanged = failed → Retry.
