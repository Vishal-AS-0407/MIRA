# Testing MIRA

Three layers, from fast and offline to slow and live. Run the first layer before every push; CI runs it on every
pull request (`.github/workflows/ci.yml`).

## 1. Offline checks (CI, every pull request)

| What | Command | Covers |
|---|---|---|
| Typecheck + style lint | `npm run lint` | server + web TypeScript, UI rules in `scripts/sc-lint.mjs` (icons, colours, touch targets) |
| Unit tests | `npm test` | ledger core, moderation, translation script check, webhooks… |
| Translations | `npm run i18n:check -- all` | every key in all 10 languages, placeholders |
| Web build | `npm run build` | production bundle |
| Flutter analyze | `cd mobile && flutter analyze` | Dart lints |
| Flutter tests | `cd mobile && flutter test` | i18n files, card parsing, widgets, moderation list parity, Goods rules, GET retry |
| Flutter screen sweep | part of `flutter test` (`test/screen_sweep_test.dart`) | 10 screens × en/ta × text 1.0/1.3 on 360 × 640: no overflow, tap targets ≥ 44, labelled |

## 2. Live checks on a developer machine (dev database, real Nexconn)

Start the dev servers on the isolated dev database (never production):

```bash
SC_ENABLED=1 MONGODB_DB=nexconn_sc_dev PORT=8787 npm run dev
```

| What | Command | Notes |
|---|---|---|
| End-to-end flow | `python3 demo-video/smoke_live.py http://localhost:8787` | Mira search → deal → offer → order → ratings, desk, inbox |
| Chats between all accounts | `node scripts/chat-matrix.mjs` | 24 accounts at once, translation and moderation; heavy, run rarely |
| Every call path | `node scripts/calls-smoke.mjs [--skip-missed]` | hang-up either side, decline, cancel, missed, voice ↔ video, lost end signal |
| One pair, chat + call | `node scripts/pair-check.mjs [--pair=N]` | light; meant for a schedule (below) |
| Load | `node scripts/sc-load-nexconn.mjs 30 120` | 30 Nexconn connections; heavy, run rarely |
| Mobile live smoke | `cd mobile && flutter test integration_test/live_smoke_test.dart -d <device>` | sign-in, connect, history, every screen |
| Mobile calls | `node scripts/call-answer.mjs [--dial=audio --dial-after=60] --hangup-after=5` + `flutter test integration_test/call_live_test.dart --plain-name "…" -d <device>` | phone → web, web → phone, and "closed app" (push → phone's call screen → Answer, with `scripts/tap-call-accept.sh`); see the test's header |

### Scheduled pair checks

To watch chat and calls over hours without bursts of Nexconn traffic, run `scripts/pair-check.mjs` every 30–60
minutes. It picks a different pair of users each half hour (deal and Goods conversations, mixed languages), sends one
message each way and places one 4-second voice call, then prints one JSON line (`--log=FILE` appends it).

## 3. Mobile on a device or emulator

```bash
adb reverse tcp:5173 tcp:5173 && adb reverse tcp:8787 tcp:8787
cd mobile && flutter run --dart-define=API_BASE=http://localhost:8787 --dart-define=WEB_BASE=http://localhost:5173
```

Calls need `WEB_BASE` on https or localhost (microphone access). What was tapped through on 1 Dec 2026 is listed in
`mobile/README.md` → "Device test" and "Calls".

## Production

After a deploy: `python3 demo-video/smoke_live.py https://mira.example.com` (adds a few demo records to
the shared database). Don't run the heavy scripts against production.

### Overnight run, 1–2 Dec 2026

Ten scheduled pair checks ran against the dev server between 23:58 IST on 1 Dec and 05:31 IST on 2 Dec, across four
user pairs (two Goods pairs from the supply-chain seed and the Amit ↔ Lakshmi deal chat). Eight passed every step:
messages arrived each way in 0.26–0.45 s, and every voice call rang, connected, ended on both sides and left its call
line in the chat. The two runs at 02:30 and 02:31 IST failed the same step: Lakshmi's instant reply to Amit was
rejected by Nexconn as "sending too frequently" (code 20604) and shown as "Not sent". Web and mobile now retry such a
send after 1 s and 2 s (PR #15); the next check on the same pair, at 05:31 IST, delivered the reply in 1.4 s after
the retry, and no check failed after the fix.
