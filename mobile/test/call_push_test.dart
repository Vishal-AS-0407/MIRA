// Calls while the app is closed: the push the server sends becomes the phone's own call screen, and Accept there
// becomes an answered call in the web call layer once the call reaches it.
import 'dart:convert';

import 'package:mira/call/call_bridge.dart';
import 'package:mira/call/call_push.dart';
import 'package:flutter_test/flutter_test.dart';

const push = {
  'type': 'call',
  'callId': '2128034052349030401',
  'uuid': '0f8fad5b-d9cb-469f-a165-70867728950e',
  'conversationId': 'deal_NQTZ0uftTJOD',
  'media': 'video',
  'fromName': 'Amit Hosiery',
  'fromUserId': 'u_amit',
};

String callMsg(String phase, {String? conv = 'deal_NQTZ0uftTJOD'}) => jsonEncode({'type': 'call', 'phase': phase, 'media': 'audio', 'conversationId': conv});

void main() {
  group('push → call screen', () {
    test('a call push parses; anything incomplete is ignored', () {
      final p = CallPushData.tryParse(push)!;
      expect(p.isCall, isTrue);
      expect((p.uuid, p.conversationId, p.media, p.fromName), (push['uuid'], 'deal_NQTZ0uftTJOD', 'video', 'Amit Hosiery'));
      expect(CallPushData.tryParse({...push, 'type': 'call_cancel', 'reason': 'answered'})!.reason, 'answered');
      expect(CallPushData.tryParse({...push, 'type': 'chat'}), isNull);
      expect(CallPushData.tryParse({...push, 'uuid': ''}), isNull);
      expect(CallPushData.tryParse({...push, 'fromName': ' '})!.fromName, 'MIRA');
      expect(CallPushData.tryParse({...push, 'media': 'smoke'})!.media, 'audio');
    });

    test('the call screen: keyed by the call UUID, video or voice, in the app language, rings 45 s', () {
      final strings = {'call.accept': 'ஏற்க', 'call.decline': 'நிராகரி', 'call.incoming_video': 'வீடியோ அழைப்பு'};
      final k = CallPushData.tryParse(push)!.toCallKit((key) => strings[key] ?? key);
      expect(k.id, push['uuid']);
      expect(k.type, 1);
      expect(k.nameCaller, 'Amit Hosiery');
      expect(k.handle, 'வீடியோ அழைப்பு');
      expect(k.duration, ringMillis);
      expect(k.android!.textAccept, 'ஏற்க');
      expect(k.android!.textDecline, 'நிராகரி');
      expect(k.ios!.configureAudioSession, isFalse);
      expect(conversationOf(k), 'deal_NQTZ0uftTJOD');
    });
  });

  group('Accept on the call screen → answered in the call layer', () {
    late List<String> js;
    late CallBridge bridge;
    setUp(() {
      js = [];
      bridge = CallBridge(webBase: 'http://localhost', asker: ({required bool video}) async => true, runJs: (s) async => js.add(s));
    });
    int accepts() => js.where((s) => s.contains('ccEmbed.accept()')).length;

    test('accepted before the call reaches the phone: answered as soon as it rings', () {
      bridge.acceptWhenRinging('deal_NQTZ0uftTJOD');
      expect(accepts(), 0);
      bridge.handlePageMessage(callMsg('idle', conv: null));
      bridge.handlePageMessage(callMsg('incoming'));
      expect(accepts(), 1);
      expect(bridge.pendingAccept, isNull);
      bridge.handlePageMessage(callMsg('incoming')); // a repeated state report does not answer twice
      expect(accepts(), 1);
    });

    test('the call already ringing when Accept arrives: answered at once', () {
      bridge.handlePageMessage(callMsg('incoming'));
      bridge.acceptWhenRinging('deal_NQTZ0uftTJOD');
      expect(accepts(), 1);
    });

    test('a different call ringing is left alone (the accepted one may still come)', () {
      bridge.acceptWhenRinging('deal_NQTZ0uftTJOD');
      bridge.handlePageMessage(callMsg('incoming', conv: 'goods_b_1_b_2'));
      expect(accepts(), 0);
      expect(bridge.pendingAccept, 'deal_NQTZ0uftTJOD');
    });
  });
}
