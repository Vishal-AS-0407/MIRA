// The chat engine on MIRA's own chat API: SSE parsing, wire-message normalisation, de-duplication, sending
// (including a moderation block), history / inbox requests, and the live stream's life cycle (reconnect, resume,
// sign-out, another user).
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mira/api/api_client.dart';
import 'package:mira/chat/chat_controller.dart';
import 'package:mira/chat/chat_engine.dart';
import 'package:mira/chat/chat_models.dart';
import 'package:mira/chat/sse.dart';

/// The server side of GET /api/chat/stream: every connection the engine opens, with a sink to write events to.
class FakeStream {
  final List<http.BaseRequest> requests = [];
  final List<StreamController<List<int>>> connections = [];

  /// Status the next connections are answered with.
  int status = 200;

  http.Client client() => MockClient.streaming((request, _) async {
        requests.add(request);
        final c = StreamController<List<int>>();
        connections.add(c);
        if (status != 200) unawaited(c.close());
        return http.StreamedResponse(c.stream, status);
      });

  void send(String event, Object data, {int? on}) => connections[on ?? connections.length - 1].add(utf8.encode('event: $event\ndata: ${jsonEncode(data)}\n\n'));

  void ready() => send('ready', {'userId': 'me'});
}

Map<String, dynamic> wire(String id, {String channelType = 'direct', String targetId = 'mira', String senderId = 'mira', String type = rcText, Object? content, int sentAt = 1000}) =>
    {'id': id, 'channelType': channelType, 'targetId': targetId, 'senderId': senderId, 'type': type, 'content': content ?? {'content': 'hello'}, 'sentAt': sentAt};

http.Response jsonResponse(Object body, [int status = 200]) => http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

/// Lets pending stream events and zero-length timers run.
Future<void> tick([int ms = 20]) => Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  group('SSE parsing', () {
    test('an event is its event and data lines, ended by a blank line', () {
      final p = SseParser();
      expect(p.addLine('event: ready'), isNull);
      expect(p.addLine('data: {"userId":"u1"}'), isNull);
      final e = p.addLine('')!;
      expect(e.event, 'ready');
      expect(e.data, '{"userId":"u1"}');
    });

    test('comment lines (pings) and blank lines alone make no event', () {
      final p = SseParser();
      expect(p.addLine(': ping'), isNull);
      expect(p.addLine(''), isNull);
      expect(p.addLine(''), isNull);
    });

    test('no event name means "message"; data lines are joined; the name does not leak into the next event', () {
      final p = SseParser();
      p.addLine('data:a');
      p.addLine('data: b');
      final first = p.addLine('')!;
      expect(first.event, 'message');
      expect(first.data, 'a\nb');
      p.addLine('event: typing');
      p.addLine('data: {}');
      expect(p.addLine('')!.event, 'typing');
      p.addLine('data: {}');
      expect(p.addLine('')!.event, 'message');
    });

    test('a byte stream cut anywhere (mid line, mid character, CRLF) gives the same events', () async {
      final bytes = utf8.encode('event: ready\r\ndata: {"userId":"u1"}\r\n\r\n: ping\n\nevent: message\ndata: {"t":"வணக்கம்"}\n\n');
      for (final size in [1, 3, 7, bytes.length]) {
        final chunks = [for (var i = 0; i < bytes.length; i += size) bytes.sublist(i, i + size > bytes.length ? bytes.length : i + size)];
        final events = await sseEvents(Stream.fromIterable(chunks)).toList();
        expect(events.map((e) => e.event), ['ready', 'message'], reason: 'chunk size $size');
        expect(jsonDecode(events[1].data), {'t': 'வணக்கம்'}, reason: 'chunk size $size');
      }
    });
  });

  group('wire messages', () {
    test('text: {content: text} becomes content.text; the channel is the receiver\'s view', () {
      final m = messageFromWire(wire('m1', content: {'content': 'Need 500 pcs'}, senderId: 'u2', targetId: 'u2'), 'me')!;
      expect(m.id, 'm1');
      expect(m.channel, const ChatChannel.direct('u2'));
      expect(m.text, 'Need 500 pcs');
      expect(m.mine, isFalse);
      expect(m.sentAt, 1000);
      expect(m.status, SendStatus.sent);
    });

    test('my own message is mine', () {
      expect(messageFromWire(wire('m1', senderId: 'me', channelType: 'group', targetId: 'g1'), 'me')!.mine, isTrue);
      expect(messageFromWire(wire('m1', senderId: 'me'), '')!.mine, isFalse);
    });

    test('a card payload is the same whether it comes as a map, a JSON string or {content: "<json>"}', () {
      const payload = {'kind': 'offer', 'title': 'Offer', 'chips': [{'id': 'accept', 'label': 'Accept'}]};
      for (final content in [payload, jsonEncode(payload), {'content': jsonEncode(payload)}]) {
        final m = messageFromWire(wire('c1', type: ccCard, content: content, channelType: 'group', targetId: 'g1'), 'me')!;
        expect(m.channel, const ChatChannel.group('g1'));
        expect(m.content['kind'], 'offer');
        expect((m.content['chips'] as List).first, {'id': 'accept', 'label': 'Accept'});
      }
    });

    test('custom types keep their payload (reply, voice, call, hint)', () {
      expect(messageFromWire(wire('r', type: ccReply, content: {'chipId': 'c1', 'label': 'Yes'}), 'me')!.content, {'chipId': 'c1', 'label': 'Yes'});
      expect(messageFromWire(wire('v', type: ccVoice, content: {'audioUrl': '/uploads/a.m4a', 'durationMs': 4200, 'lang': 'ta', 'transcript': 'x'}), 'me')!.content['durationMs'], 4200);
      expect(messageFromWire(wire('k', type: ccCall, content: {'content': '{"media":"audio","outcome":"missed"}'}), 'me')!.content['outcome'], 'missed');
      expect(messageFromWire(wire('h', type: ccHint, content: {'text': 'tip'}), 'me')!.text, 'tip');
    });

    test('MIRA Updates arrives on the system channel', () {
      final m = messageFromWire(wire('s1', channelType: 'system', targetId: updatesId, senderId: updatesId), 'me')!;
      expect(m.channel, ChatChannel.updates);
    });

    test('a channel given by the caller wins (history of one channel)', () {
      final m = messageFromWire(wire('s1', channelType: 'direct', targetId: updatesId), 'me', channel: ChatChannel.updates)!;
      expect(m.channel, ChatChannel.updates);
    });

    test('anything that is not a wire message is dropped', () {
      expect(messageFromWire(null, 'me'), isNull);
      expect(messageFromWire('nope', 'me'), isNull);
      expect(messageFromWire({'id': '', 'channelType': 'direct', 'targetId': 'x', 'type': rcText}, 'me'), isNull);
      expect(messageFromWire(wire('m', channelType: 'ultra'), 'me'), isNull);
      expect(messageFromWire({...wire('m'), 'type': ''}, 'me'), isNull);
    });
  });

  group('de-duplication', () {
    test('an id counts once', () {
      final seen = SeenIds();
      expect(seen.add('a'), isTrue);
      expect(seen.add('a'), isFalse);
      expect(seen.add('b'), isTrue);
    });

    test('the oldest ids are forgotten past the capacity', () {
      final seen = SeenIds(capacity: 2);
      seen
        ..add('a')
        ..add('b')
        ..add('c');
      expect(seen.add('c'), isFalse);
      expect(seen.add('b'), isFalse);
      expect(seen.add('a'), isTrue);
    });
  });

  group('engine', () {
    late FakeStream stream;
    late List<http.Request> rest;
    late http.Response Function(http.Request r) answer;
    late ChatEngine engine;

    setUp(() {
      stream = FakeStream();
      rest = [];
      answer = (_) => jsonResponse({});
      final api = ApiClient(
        baseUrl: 'http://test',
        client: MockClient((r) async {
          rest.add(r);
          return answer(r);
        }),
      )..token = 'tok-me';
      engine = ChatEngine(
        api: api,
        streamClient: stream.client,
        connectGrace: const Duration(milliseconds: 200),
        backoff: const [Duration(milliseconds: 1)],
      );
    });

    tearDown(() => engine.disconnect());

    Future<void> connected() async {
      final f = engine.connect(token: 'tok-me', userId: 'me');
      await tick();
      stream.ready();
      await f;
      await tick();
    }

    test('connect opens one stream with the session token and is connected on "ready"', () async {
      final states = <ConnState>[];
      engine.state.addListener(() => states.add(engine.state.value));
      await connected();
      await engine.connect(token: 'tok-me', userId: 'me'); // every screen calls it
      expect(stream.requests, hasLength(1));
      expect(stream.requests.single.url.path, '/api/chat/stream');
      expect(stream.requests.single.url.query, isEmpty, reason: 'the token is not put in the URL');
      expect(stream.requests.single.headers['Authorization'], 'Bearer tok-me');
      expect(states, [ConnState.connecting, ConnState.connected]);
      expect(engine.isConnected, isTrue);
      expect(engine.myId, 'me');
    });

    test('connect without a session fails', () async {
      await expectLater(engine.connect(token: '', userId: 'me'), throwsA(isA<ChatException>()));
      await expectLater(engine.history(ChatChannel.mira), throwsA(isA<ChatException>().having((e) => e.code, 'code', -5)));
      expect(stream.requests, isEmpty);
    });

    test('a slow stream does not hold screens: connect completes after the grace time, history still works', () async {
      answer = (_) => jsonResponse({'messages': [wire('m1')]});
      await engine.connect(token: 'tok-me', userId: 'me'); // no "ready" sent
      expect(engine.isConnected, isFalse);
      expect(await engine.history(ChatChannel.mira), hasLength(1));
      // "ready" after the grace time counts as a reconnect: screens load what they missed.
      var reconnects = 0;
      final sub = engine.reconnects.listen((_) => reconnects++);
      stream.ready();
      await tick();
      expect(engine.isConnected, isTrue);
      expect(reconnects, 1);
      await sub.cancel();
    });

    test('a refused stream (signed out) fails connect and is not retried', () async {
      stream.status = 401;
      await expectLater(engine.connect(token: 'tok-me', userId: 'me'), throwsA(isA<ChatException>().having((e) => e.code, 'code', 401)));
      expect(engine.state.value, ConnState.error);
      await tick(40);
      expect(stream.requests, hasLength(1));
      // The next screen tries again.
      stream.status = 200;
      final f = engine.connect(token: 'tok-me', userId: 'me');
      await tick();
      stream.ready();
      await f;
      expect(engine.isConnected, isTrue);
    });

    test('stream messages reach listeners once each; typing from others only; call signals are ignored', () async {
      final got = <ChatMessage>[];
      final typing = <TypingEvent>[];
      final subs = [engine.messages.listen(got.add), engine.typing.listen(typing.add)];
      await connected();
      stream.send('message', wire('m1', content: {'content': 'one'}));
      stream.send('message', wire('m1', content: {'content': 'one'}));
      stream.send('message', wire('m2', channelType: 'group', targetId: 'g1', senderId: 'u2', type: ccCard, content: {'kind': 'offer'}));
      stream.send('message', {'not': 'a message'});
      stream.connections.last.add(utf8.encode('event: message\ndata: {broken\n\n: ping\n\n'));
      stream.send('typing', {'channelType': 'group', 'targetId': 'g1', 'userId': 'u2', 'typingType': rcText});
      stream.send('typing', {'channelType': 'group', 'targetId': 'g1', 'userId': 'me', 'typingType': rcText});
      stream.send('call', {'from': 'u2', 'data': {'kind': 'ring'}, 'at': 1});
      await tick();
      expect(got.map((m) => m.id), ['m1', 'm2']);
      expect(got.first.text, 'one');
      expect(got.last.channel, const ChatChannel.group('g1'));
      expect(typing.single.userId, 'u2');
      expect(typing.single.channel, const ChatChannel.group('g1'));
      for (final s in subs) {
        await s.cancel();
      }
    });

    test('sendText posts {content: text} and my message shows once, whichever copy comes first', () async {
      final got = <ChatMessage>[];
      final sub = engine.messages.listen(got.add);
      await connected();
      answer = (_) => jsonResponse({'id': 'm9', 'sentAt': 5000, 'masked': false, 'content': {'content': 'hi'}});

      // Answer first, then the stream's copy.
      final sent = await engine.sendText(const ChatChannel.group('g1'), 'hi');
      stream.send('message', wire('m9', channelType: 'group', targetId: 'g1', senderId: 'me', content: {'content': 'hi'}));
      await tick();
      expect(rest.single.url.path, '/api/chat/send');
      expect(rest.single.headers['Authorization'], 'Bearer tok-me');
      expect(jsonDecode(rest.single.body), {'channelType': 'group', 'targetId': 'g1', 'type': rcText, 'content': {'content': 'hi'}});
      expect(sent.id, 'm9');
      expect(sent.mine, isTrue);
      expect(sent.text, 'hi');
      expect(sent.sentAt, 5000);
      expect(got.map((m) => m.id), ['m9']);

      // The stream's copy first (the server pushes before it answers), then the answer.
      answer = (_) {
        stream.send('message', wire('m10', senderId: 'me', content: {'content': 'again'}));
        return jsonResponse({'id': 'm10', 'sentAt': 6000, 'content': {'content': 'again'}});
      };
      await engine.sendText(ChatChannel.mira, 'again');
      await tick();
      expect(got.map((m) => m.id), ['m9', 'm10']);
      expect(got.last.mine, isTrue);
      await sub.cancel();
    });

    test('a masked word comes back as the server stored it', () async {
      await connected();
      answer = (_) => jsonResponse({'id': 'm1', 'sentAt': 1, 'masked': true, 'content': {'content': 'you ***'}});
      expect((await engine.sendText(ChatChannel.mira, 'you idiot')).text, 'you ***');
    });

    test('sendCustom posts the payload as the content', () async {
      await connected();
      answer = (_) => jsonResponse({'id': 'm2', 'sentAt': 1, 'content': {'chipId': 'c1', 'label': 'Yes'}});
      final sent = await engine.sendCustom(ChatChannel.mira, ccReply, {'chipId': 'c1', 'label': 'Yes'});
      expect(jsonDecode(rest.single.body), {'channelType': 'direct', 'targetId': 'mira', 'type': ccReply, 'content': {'chipId': 'c1', 'label': 'Yes'}});
      expect(sent.content, {'chipId': 'c1', 'label': 'Yes'});
    });

    test('a send moderation blocks throws ChatBlockedException; other failures stay API errors', () async {
      final got = <ChatMessage>[];
      final sub = engine.messages.listen(got.add);
      await connected();
      answer = (_) => jsonResponse({'error': 'This message was not delivered.', 'blocked': true}, 422);
      await expectLater(engine.sendText(ChatChannel.mira, 'x'), throwsA(isA<ChatBlockedException>()));
      answer = (_) => jsonResponse({'error': 'You are not in this chat.'}, 403);
      await expectLater(engine.sendText(const ChatChannel.group('g9'), 'x'), throwsA(isA<ApiException>().having((e) => e.status, 'status', 403)));
      expect(got, isEmpty);
      await sub.cancel();
    });

    test('the controller shows a server-blocked text as blocked, not as failed', () async {
      await connected();
      answer = (r) => r.url.path == '/api/chat/send' ? jsonResponse({'blocked': true}, 422) : jsonResponse({'messages': []});
      final c = ChatController(channel: ChatChannel.mira, myLang: 'en', engine: engine);
      await c.start();
      await c.sendText('fine on the phone, blocked by the server');
      expect(c.messages.single.status, SendStatus.blocked);
      c.dispose();
    });

    test('history asks for one page of the channel and keeps the server order', () async {
      await connected();
      answer = (_) => jsonResponse({
            'messages': [wire('a', sentAt: 10), wire('b', sentAt: 20, senderId: 'me'), {'junk': true}],
          });
      final page = await engine.history(ChatChannel.updates, before: 99);
      expect(rest.single.method, 'GET');
      expect(rest.single.url.path, '/api/chat/history');
      expect(rest.single.url.queryParameters, {'channelType': 'system', 'targetId': updatesId, 'limit': '${ChatEngine.historyPage}', 'before': '99'});
      expect(page.map((m) => m.id), ['a', 'b']);
      expect(page.every((m) => m.channel == ChatChannel.updates), isTrue);
      expect(page.last.mine, isTrue);
      rest.clear();
      await engine.history(const ChatChannel.group('g1'));
      expect(rest.single.url.queryParameters, {'channelType': 'group', 'targetId': 'g1', 'limit': '${ChatEngine.historyPage}'});
    });

    test('listChannels maps the inbox; a failed request gives an empty list', () async {
      await connected();
      answer = (_) => jsonResponse({
            'channels': [
              {'channelType': 'direct', 'targetId': 'mira', 'latest': wire('m1'), 'unread': 2, 'updatedAt': 1000},
              {'channelType': 'system', 'targetId': updatesId, 'latest': null, 'unread': 0, 'updatedAt': 0},
              {'channelType': 'group', 'targetId': 'g1', 'latest': wire('m2', channelType: 'group', targetId: 'g1', senderId: 'me'), 'unread': 0, 'updatedAt': 5},
            ],
          });
      final list = await engine.listChannels();
      expect(rest.single.url.path, '/api/chat/channels');
      expect(list.map((s) => s.channel), [ChatChannel.mira, ChatChannel.updates, const ChatChannel.group('g1')]);
      expect(list.first.unread, 2);
      expect(list.first.latest!.text, 'hello');
      expect(list[1].latest, isNull);
      expect(list.last.latest!.mine, isTrue);
      answer = (_) => jsonResponse({'error': 'x'}, 500);
      expect(await engine.listChannels(), isEmpty);
    });

    test('markRead and typing are plain posts; typing is throttled and not sent on the system channel', () async {
      await connected();
      engine.markRead(ChatChannel.updates, ['m1']);
      engine.sendTyping(const ChatChannel.group('g1'));
      engine.sendTyping(const ChatChannel.group('g1'));
      engine.sendTyping(ChatChannel.updates);
      await tick();
      expect(rest.map((r) => r.url.path), ['/api/chat/read', '/api/chat/typing']);
      expect(jsonDecode(rest.first.body), {'channelType': 'system', 'targetId': updatesId});
      expect(jsonDecode(rest.last.body), {'channelType': 'group', 'targetId': 'g1', 'typingType': rcText});
    });

    test('a dropped stream is reopened and announced, so screens can load what they missed', () async {
      var reconnects = 0;
      final sub = engine.reconnects.listen((_) => reconnects++);
      await connected();
      expect(reconnects, 0);
      await stream.connections.last.close(); // the server or the network ends it
      await tick(40);
      expect(stream.requests, hasLength(2));
      expect(engine.state.value, ConnState.connecting);
      stream.ready();
      await tick();
      expect(engine.isConnected, isTrue);
      expect(reconnects, 1);
      // A message the first connection already delivered is not repeated.
      final got = <ChatMessage>[];
      final msgs = engine.messages.listen(got.add);
      stream.send('message', wire('n1'));
      stream.send('message', wire('n1'));
      await tick();
      expect(got, hasLength(1));
      await msgs.cancel();
      await sub.cancel();
    });

    test('a failing server is retried until it answers', () async {
      stream.status = 503;
      final f = engine.connect(token: 'tok-me', userId: 'me');
      await tick(60);
      expect(stream.requests.length, greaterThan(2));
      stream.status = 200;
      await tick(40);
      stream.ready();
      await f;
      await tick();
      expect(engine.isConnected, isTrue);
    });

    test('a stream that goes silent (no pings) is treated as dead and reopened', () async {
      engine = ChatEngine(
        api: ApiClient(baseUrl: 'http://test', client: MockClient((_) async => jsonResponse({}))),
        streamClient: stream.client,
        silenceLimit: const Duration(milliseconds: 60),
        backoff: const [Duration(milliseconds: 1)],
      );
      final f = engine.connect(token: 'tok-me', userId: 'me');
      await tick();
      stream.ready();
      await f;
      await tick(150);
      expect(stream.requests.length, greaterThan(1));
    });

    test('resume reopens a stream that died in the background, and leaves a live one alone', () async {
      engine = ChatEngine(
        api: ApiClient(baseUrl: 'http://test', client: MockClient((_) async => jsonResponse({}))),
        streamClient: stream.client,
        backoff: const [Duration(minutes: 5)], // the retry alone would be far too late
      );
      final f = engine.connect(token: 'tok-me', userId: 'me');
      await tick();
      stream.ready();
      await f;
      engine.resume();
      await tick();
      expect(stream.requests, hasLength(1));
      await stream.connections.last.close();
      await tick();
      expect(engine.state.value, ConnState.disconnected);
      engine.resume();
      await tick();
      expect(stream.requests, hasLength(2));
      stream.ready();
      await tick();
      expect(engine.isConnected, isTrue);
    });

    test('disconnect closes the stream, forgets the session and stops retrying', () async {
      await connected();
      var closed = false;
      stream.connections.last.onCancel = () => closed = true;
      await engine.disconnect();
      await tick(40);
      expect(closed, isTrue);
      expect(engine.state.value, ConnState.idle);
      expect(engine.myId, isEmpty);
      expect(stream.requests, hasLength(1));
      engine.resume();
      await tick();
      expect(stream.requests, hasLength(1));
      await expectLater(engine.history(ChatChannel.mira), throwsA(isA<ChatException>()));
    });

    test('signing in as another user opens a new stream with that token; nothing of the first one leaks', () async {
      final got = <ChatMessage>[];
      final sub = engine.messages.listen(got.add);
      await connected();
      stream.send('message', wire('m1'));
      await tick();
      var firstClosed = false;
      stream.connections.first.onCancel = () => firstClosed = true;
      await engine.disconnect();

      final f = engine.connect(token: 'tok-other', userId: 'other');
      await tick();
      expect(firstClosed, isTrue);
      expect(stream.requests, hasLength(2));
      expect(stream.requests.last.headers['Authorization'], 'Bearer tok-other');
      stream.ready();
      await f;
      // Late data on the first user's connection goes nowhere.
      stream.connections.first.add(utf8.encode('event: message\ndata: ${jsonEncode(wire('old'))}\n\n'));
      // The same id is new for this user, and "mine" follows the new user.
      stream.send('message', wire('m1', senderId: 'other'));
      await tick();
      expect(got.map((m) => m.id), ['m1', 'm1']);
      expect(got.last.mine, isTrue);
      expect(engine.myId, 'other');
      await sub.cancel();
    });

    test('switching user without signing out first also replaces the stream', () async {
      await connected();
      final f = engine.connect(token: 'tok-other', userId: 'other');
      await tick();
      stream.ready();
      await f;
      expect(stream.requests, hasLength(2));
      expect(engine.myId, 'other');
      expect(engine.isConnected, isTrue);
    });
  });
}
