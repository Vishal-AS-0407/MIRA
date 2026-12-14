// Live call tests on a simulator or device (local dev server), with the web call layer running inside the
// app's WebView exactly as in the app. Lakshmi is on the web app (scripts/call-answer.mjs); each call must ring,
// connect and end. Run one test at a time with its web side:
//   phone → web:  node scripts/call-answer.mjs --hangup-after=5 &
//                 flutter test integration_test/call_live_test.dart --plain-name "phone → web" -d <device> $DEFINES
//   web → phone:  node scripts/call-answer.mjs --dial=audio --dial-after=40 --hangup-after=5 &
//                 flutter test integration_test/call_live_test.dart --plain-name "web → phone" -d <device> $DEFINES
//   closed app:   adb reverse tcp:8799 tcp:8799
//                 node scripts/call-answer.mjs --dial=audio --dial-after=70 --hangup-after=5 --signal-port=8799 > web.log &
//                 scripts/tap-call-accept.sh web.log &      # taps Answer on the phone's call screen once it shows
//                 flutter test integration_test/call_live_test.dart --plain-name "closed app" -d <android device> $DEFINES
//   DEFINES="--dart-define=API_BASE=http://localhost:8787 --dart-define=WEB_BASE=http://localhost:5173"
// `flutter test` reinstalls the app, which resets the microphone grant, and nobody is there to tap Allow. Grant it
// while the test starts:
//   iOS:     xcrun simctl privacy booted grant microphone ai.mira.app   (before the run)
//   Android: for i in $(seq 60); do adb shell pm grant ai.mira.app android.permission.RECORD_AUDIO; sleep 2; done &
import 'package:mira/api/api_client.dart';
import 'package:mira/api/json.dart';
import 'package:mira/call/call_bridge.dart';
import 'package:mira/call/call_layer.dart';
import 'package:mira/call/call_push.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

const amit = '9000000001';
const conversation = 'deal_NQTZ0uftTJOD'; // Amit ↔ Lakshmi

/// Pumps until [done] or [seconds] pass; returns whether [done] became true.
Future<bool> waitFor(WidgetTester tester, bool Function() done, {int seconds = 30}) async {
  for (var i = 0; i < seconds * 4 && !done(); i++) {
    await tester.pump(const Duration(milliseconds: 250));
  }
  return done();
}

/// Amit signed in, with the call layer on screen and connected (unless [connect] is false: the app as it starts
/// from a push, its call layer still offline); [phases] records every call phase change.
Future<({CallBridge bridge, List<String> phases, Map<String, dynamic> detail, String token})> signedInCallLayer(WidgetTester tester, {bool connect = true}) async {
  final api = ApiClient();
  final token = asStr(asMap(await api.post('/api/auth/verify', {'phone': amit, 'otp': '123456'}))['token']);
  api.token = token;
  final detail = asMap(await api.get('/api/conversations/$conversation'));
  final bridge = CallBridge();
  final phases = <String>[];
  bridge.addListener(() {
    if (phases.isEmpty || phases.last != bridge.phase) phases.add(bridge.phase);
  });
  await tester.pumpWidget(MaterialApp(home: CallLayer(bridge: bridge, child: const Scaffold(body: Center(child: Text('call test'))))));
  if (connect) await connectCallLayer(tester, bridge, token);
  return (bridge: bridge, phases: phases, detail: detail, token: token);
}

Future<void> connectCallLayer(WidgetTester tester, CallBridge bridge, String token) async {
  bridge.signIn(token);
  expect(await waitFor(tester, () => bridge.chatState == 'connected', seconds: 60), isTrue, reason: 'the call page connects to the server (chat state ${bridge.chatState})');
  await tester.pump(const Duration(seconds: 2));
}

/// The call ends (Lakshmi hangs up after a few seconds; otherwise hang up from here) and the call screen closes.
Future<void> expectEnds(WidgetTester tester, CallBridge bridge, List<String> phases) async {
  if (!await waitFor(tester, () => bridge.phase == 'idle' || bridge.phase == 'ended', seconds: 20)) await bridge.hangUp();
  expect(await waitFor(tester, () => bridge.phase == 'idle', seconds: 20), isTrue, reason: 'the call screen closes (phases: $phases)');
  debugPrint('CALL phases: ${phases.join(' → ')}');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('phone → web voice call rings, connects and ends', (tester) async {
    final (:bridge, :phases, :detail, token: _) = await signedInCallLayer(tester);
    final c = asMap(detail['conversation']);
    final cp = asMap(detail['counterpart']);
    final peer = CallPeer(userId: asStr(asList(cp['userIds']).first), name: asStr(cp['name']));
    await bridge.call(peer, 'audio', channelId: asStrOrNull(c['channelId']) ?? asStrOrNull(c['channel_id']), conversationId: conversation);

    expect(await waitFor(tester, () => bridge.phase == 'active', seconds: 60), isTrue, reason: 'the call connects (phases: $phases)');
    await expectEnds(tester, bridge, phases);
    expect(phases, containsAllInOrder(['outgoing', 'active']));
  });

  testWidgets('web → phone voice call rings on the phone, is answered there and ends', (tester) async {
    final (:bridge, :phases, detail: _, token: _) = await signedInCallLayer(tester);
    expect(await waitFor(tester, () => bridge.phase == 'incoming', seconds: 120), isTrue, reason: 'the call rings on the phone (phases: $phases)');
    await tester.pump(const Duration(seconds: 1));
    // Answer on the web call screen inside the WebView, as a tap on its Accept button would.
    await bridge.controller!.runJavaScript("document.querySelector('[data-call-action=\"accept\"]').click()");
    expect(await waitFor(tester, () => bridge.phase == 'active', seconds: 30), isTrue, reason: 'the call connects (phases: $phases)');
    await expectEnds(tester, bridge, phases);
    expect(phases, containsAllInOrder(['incoming', 'active']));
  });

  testWidgets('closed app: the push shows the phone\'s call screen; Accept there answers the call when it arrives', (tester) async {
    // As after a cold start from a push: the call layer is not connected when the call is placed.
    final (:bridge, :phases, detail: _, :token) = await signedInCallLayer(tester, connect: false);
    final pushes = CallPushes(ApiClient(), bridge);
    await pushes.start();
    // The push comes when the call is placed: wait for the web side (call-answer.mjs --signal-port=8799) to dial.
    final signal = ApiClient(baseUrl: 'http://localhost:8799');
    var placed = false;
    for (var i = 0; i < 120 && !placed; i++) {
      placed = await signal.get('/').then((r) => asMap(r)['phase'] != 'idle', onError: (Object _) => false);
      if (!placed) await tester.pump(const Duration(seconds: 2));
    }
    expect(placed, isTrue, reason: 'the web side placed the call');
    // What FCM would deliver (server/src/push/senders.ts fcmMessage): the phone shows its own call screen.
    await handleCallPush({'type': 'call', 'callId': 'live-test', 'uuid': '7d444840-9dc0-11d1-b245-5ffdce74fad2', 'conversationId': conversation, 'media': 'audio', 'fromName': 'Lakshmi Knits', 'fromUserId': 'u_lakshmi'});
    // scripts/tap-call-accept.sh taps Answer on it.
    expect(await waitFor(tester, () => bridge.pendingAccept != null, seconds: 180), isTrue, reason: 'Accept tapped on the phone\'s call screen');
    await connectCallLayer(tester, bridge, token); // the app opens: its call layer connects and the waiting call rings
    expect(await waitFor(tester, () => bridge.phase == 'active', seconds: 40), isTrue, reason: 'answered by itself after Accept (phases: $phases)');
    await expectEnds(tester, bridge, phases);
    expect(phases, containsAllInOrder(['incoming', 'active']));
    await pushes.stop();
  });
}
