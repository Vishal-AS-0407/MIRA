// Single chat facade for the whole app, on MIRA's own chat server (mirrors web/src/chat/engine.ts): the server
// stores every message and delivers it live over Server-Sent Events (GET /api/chat/stream); sending, history, the
// inbox, read state and typing are plain REST calls under /api/chat, signed with the app's own session token.
// The engine exposes a broadcast stream of normalised messages for every channel (Mira direct channel, deal group
// channels, MIRA Updates system channel).
import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../api/api_client.dart';
import '../api/json.dart';
import 'chat_models.dart';
import 'sse.dart';

enum ConnState { idle, connecting, connected, disconnected, error }

/// A chat failure that is not a plain REST error: -5 not signed in, or the HTTP status the live stream was
/// refused with (401 signed out, 409 the server runs another chat provider).
class ChatException implements Exception {
  ChatException(this.code, [this.detail]);
  final int code;
  final String? detail;
  @override
  String toString() => 'ChatException($code${detail == null ? '' : ': $detail'})';
}

/// The server's moderation stopped a message (422 `{blocked: true}`): it was not stored or delivered.
class ChatBlockedException extends ChatException {
  ChatBlockedException() : super(422, 'blocked');
}

/// Ids already delivered, so a message that arrives both as the answer to my send and on the stream shows once.
class SeenIds {
  SeenIds({this.capacity = 2000});
  final int capacity;
  final LinkedHashSet<String> _ids = LinkedHashSet<String>();

  /// True the first time [id] is seen.
  bool add(String id) {
    if (!_ids.add(id)) return false;
    if (_ids.length > capacity) _ids.remove(_ids.first);
    return true;
  }

  void clear() => _ids.clear();
}

ChatChannel? channelFromWire(Object? type, Object? targetId) {
  final id = asStr(targetId);
  if (id.isEmpty) return null;
  return switch (type) {
    'direct' => ChatChannel.direct(id),
    'group' => ChatChannel.group(id),
    'system' => ChatChannel.system(id),
    _ => null,
  };
}

/// A server WireMessage `{id, channelType, targetId, senderId, type, content, sentAt}` as a [ChatMessage]; null
/// when it is not one. [channel] overrides the wire's channel (history is asked for one channel).
ChatMessage? messageFromWire(Object? raw, String myId, {ChatChannel? channel}) {
  final w = asMapOrNull(raw);
  if (w == null) return null;
  final id = asStr(w['id']);
  final type = asStr(w['type']);
  final ch = channel ?? channelFromWire(w['channelType'], w['targetId']);
  if (id.isEmpty || type.isEmpty || ch == null) return null;
  final sender = asStr(w['senderId']);
  final sentAt = asInt(w['sentAt']);
  return ChatMessage(
    id: id,
    channel: ch,
    senderId: sender,
    type: type,
    content: normalizeContent(type, w['content']),
    sentAt: sentAt > 0 ? sentAt : DateTime.now().millisecondsSinceEpoch,
    mine: myId.isNotEmpty && sender == myId,
  );
}

ApiClient get _appApi => api;

class ChatEngine {
  /// [api] carries the session token for the REST calls; [streamClient] makes the HTTP client of one live-stream
  /// connection (closed to drop it). Both are replaced in tests.
  ChatEngine({
    ApiClient? api,
    http.Client Function()? streamClient,
    this.connectGrace = const Duration(seconds: 4),
    this.openTimeout = const Duration(seconds: 75),
    this.silenceLimit = const Duration(seconds: 60),
    this.backoff = const [Duration(seconds: 1), Duration(seconds: 2), Duration(seconds: 4), Duration(seconds: 8), Duration(seconds: 15), Duration(seconds: 30)],
  })  : _api = api ?? _appApi,
        _newClient = streamClient ?? http.Client.new;

  static final ChatEngine instance = ChatEngine();

  static const int historyPage = 30;

  final ApiClient _api;
  final http.Client Function() _newClient;

  /// How long [connect] waits for the stream before letting screens go on: history and sends are plain requests
  /// and work without it.
  final Duration connectGrace;

  /// Limit for the stream request to be answered (the server's free host can take ~50 s to wake).
  final Duration openTimeout;

  /// The server writes a ping every 25 s; a stream silent for this long is dead (common on mobile data) and reopened.
  final Duration silenceLimit;

  /// Pauses before reopening a dropped stream; the last one repeats.
  final List<Duration> backoff;

  final _messages = StreamController<ChatMessage>.broadcast();
  final _typing = StreamController<TypingEvent>.broadcast();
  final _reconnects = StreamController<void>.broadcast();
  final ValueNotifier<ConnState> state = ValueNotifier(ConnState.idle);

  Stream<ChatMessage> get messages => _messages.stream;
  Stream<TypingEvent> get typing => _typing.stream;

  /// Fires when the live stream is back after a gap (dropped connection, app resumed, slow first connect):
  /// messages sent meanwhile were not delivered live, so listeners load them again.
  Stream<void> get reconnects => _reconnects.stream;

  String myId = '';
  String? _token;
  String? _sessionKey;
  Future<void>? _connecting;
  Completer<void>? _ready;
  Timer? _graceTimer;
  Timer? _retryTimer;
  http.Client? _client;
  StreamSubscription<SseEvent>? _sub;
  int _openSeq = 0;
  int _openStartedAt = 0;
  int _lastByteAt = 0;
  int _attempt = 0;
  final SeenIds _seen = SeenIds();
  final Map<String, int> _typingSentAt = {};

  bool get isConnected => state.value == ConnState.connected;

  static int _now() => DateTime.now().millisecondsSinceEpoch;

  // ── Connection ──────────────────────────────────────────────────────────
  /// Opens the live stream for this user; safe to call from every screen (one stream per session). Completes when
  /// the stream is ready or after [connectGrace], and fails only when the server refuses the session.
  Future<void> connect({required String token, required String userId}) {
    if (token.isEmpty || userId.isEmpty) {
      state.value = ConnState.error;
      return Future.error(ChatException(-5, 'not signed in'));
    }
    final key = '$userId:$token';
    final current = _connecting;
    if (current != null && _sessionKey == key) {
      resume(); // a screen asks again (reload, pull to refresh): do not sit out a retry pause
      return current;
    }
    // A new session (first connect, another user, a fresh token): nothing of the previous one is kept.
    _reset();
    _sessionKey = key;
    _token = token;
    myId = userId;
    final ready = Completer<void>();
    _ready = ready;
    _graceTimer = Timer(connectGrace, () {
      if (!ready.isCompleted) ready.complete();
    });
    final f = ready.future;
    _connecting = f;
    unawaited(_open());
    return f;
  }

  /// Signed out: closes the stream and forgets the session.
  Future<void> disconnect() async {
    _reset();
    state.value = ConnState.idle;
  }

  /// The app is in the foreground again: the OS may have cut the stream while it was in the background, so reopen
  /// it now instead of waiting for the next retry or for the silence limit.
  void resume() {
    if (_token == null) return;
    final now = _now();
    final alive = _sub != null && now - _lastByteAt < const Duration(seconds: 40).inMilliseconds;
    final opening = _sub == null && _client != null && now - _openStartedAt < const Duration(seconds: 10).inMilliseconds;
    if (alive || opening) return;
    _attempt = 0;
    unawaited(_open());
  }

  void _reset() {
    _openSeq++;
    _closeStream();
    _retryTimer?.cancel();
    _graceTimer?.cancel();
    final ready = _ready;
    if (ready != null && !ready.isCompleted) ready.complete();
    _ready = null;
    _connecting = null;
    _sessionKey = null;
    _token = null;
    myId = '';
    _attempt = 0;
    _seen.clear();
    _typingSentAt.clear();
  }

  void _closeStream() {
    final sub = _sub;
    _sub = null;
    if (sub != null) unawaited(sub.cancel().catchError((Object _) {}));
    _client?.close();
    _client = null;
  }

  Future<void> _open() async {
    final token = _token;
    if (token == null) return;
    final seq = ++_openSeq;
    _retryTimer?.cancel();
    _closeStream();
    state.value = ConnState.connecting;
    final client = _newClient();
    _client = client;
    _openStartedAt = _now();
    try {
      // The token goes in the Authorization header (the server also accepts ?token= for browsers' EventSource).
      final req = http.Request('GET', _api.uri('/api/chat/stream'))
        ..headers['Accept'] = 'text/event-stream'
        ..headers['Cache-Control'] = 'no-cache'
        ..headers['Authorization'] = 'Bearer $token';
      final res = await client.send(req).timeout(openTimeout);
      if (seq != _openSeq) {
        client.close();
        return;
      }
      if (res.statusCode != 200) {
        _closeStream();
        // Signed out, or the server runs another chat provider: retrying cannot help.
        if (const {401, 403, 409}.contains(res.statusCode)) return _refused(ChatException(res.statusCode, 'chat stream refused'));
        return _retryLater(seq);
      }
      _lastByteAt = _now();
      final bytes = res.stream.map((chunk) {
        _lastByteAt = _now();
        return chunk;
      }).timeout(silenceLimit);
      _sub = sseEvents(bytes).listen(
        (e) {
          if (seq == _openSeq) _onEvent(e);
        },
        onError: (Object _) => _dropped(seq),
        onDone: () => _dropped(seq),
        cancelOnError: true,
      );
    } catch (_) {
      if (seq != _openSeq) return;
      _closeStream();
      _retryLater(seq);
    }
  }

  void _dropped(int seq) {
    if (seq != _openSeq) return;
    _closeStream();
    _retryLater(seq);
  }

  void _retryLater(int seq) {
    if (seq != _openSeq || _token == null) return;
    state.value = ConnState.disconnected;
    final delay = backoff[_attempt < backoff.length ? _attempt : backoff.length - 1];
    _attempt++;
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, () {
      if (seq == _openSeq) unawaited(_open());
    });
  }

  void _refused(ChatException e) {
    _graceTimer?.cancel();
    final ready = _ready;
    // The next connect() starts over (the caller may have a fresh token by then).
    _connecting = null;
    _sessionKey = null;
    state.value = ConnState.error;
    if (ready != null && !ready.isCompleted) {
      ready.future.ignore(); // nobody may be waiting
      ready.completeError(e);
    }
  }

  void _onEvent(SseEvent e) {
    Object? data;
    try {
      data = jsonDecode(e.data);
    } catch (_) {
      return;
    }
    switch (e.event) {
      case 'ready':
        _attempt = 0;
        state.value = ConnState.connected;
        final ready = _ready;
        if (ready != null && !ready.isCompleted) {
          _graceTimer?.cancel();
          ready.complete();
        } else {
          _reconnects.add(null);
        }
      case 'message':
        final m = messageFromWire(data, myId);
        if (m != null && _seen.add(m.id)) _messages.add(m);
      case 'typing':
        final d = asMap(data);
        final channel = channelFromWire(d['channelType'], d['targetId']);
        final uid = asStr(d['userId']);
        if (channel == null || uid.isEmpty || uid == myId) return;
        _typing.add(TypingEvent(channel, uid, _now()));
      // 'call' (call signalling) is handled by the web call layer in its own connection (call/call_bridge.dart).
    }
  }

  // ── Facade ──────────────────────────────────────────────────────────────
  /// Newest page before [before] (ms; null = latest), returned oldest → newest.
  Future<List<ChatMessage>> history(ChatChannel channel, {int? before}) async {
    await _session();
    final query = Uri(queryParameters: {
      'channelType': channel.kind.name,
      'targetId': channel.targetId,
      'limit': '$historyPage',
      if (before != null && before > 0) 'before': '$before',
    }).query;
    final r = await _api.get('/api/chat/history?$query');
    final me = myId;
    return _list(r, 'messages').map((w) => messageFromWire(w, me, channel: channel)).whereType<ChatMessage>().toList();
  }

  Future<ChatMessage> sendText(ChatChannel channel, String text) => _send(channel, rcText, {'content': text});

  /// Sends a MIRA custom message (e.g. CC:Reply {chipId, label}).
  Future<ChatMessage> sendCustom(ChatChannel channel, String type, Map<String, dynamic> fields) => _send(channel, type, fields);

  /// Throws [ChatBlockedException] when moderation stops the message, [ApiException] when the request fails.
  Future<ChatMessage> _send(ChatChannel channel, String type, Map<String, dynamic> content) async {
    await _session();
    final me = myId;
    Map<String, dynamic> r;
    try {
      r = asMap(await _api.post('/api/chat/send', {'channelType': channel.kind.name, 'targetId': channel.targetId, 'type': type, 'content': content}));
    } on ApiException catch (e) {
      if (e.status == 422 && asBool(asMap(e.body)['blocked'])) throw ChatBlockedException();
      rethrow;
    }
    final id = asStr(r['id']);
    final sentAt = asInt(r['sentAt']);
    final sent = ChatMessage(
      id: id.isEmpty ? 'tmp_${DateTime.now().microsecondsSinceEpoch}' : id,
      channel: channel,
      senderId: me,
      type: type,
      // The server answers with the content as stored (a milder word may have been masked).
      content: normalizeContent(type, r['content'] ?? content),
      sentAt: sentAt > 0 ? sentAt : _now(),
      mine: true,
    );
    // The stream delivers my own sends too: whichever copy comes first is the one listeners get.
    if (_seen.add(sent.id)) _messages.add(sent);
    return sent;
  }

  /// Throttled typing indicator (direct and group channels).
  void sendTyping(ChatChannel channel) {
    if (!isConnected || channel.kind == ChannelKind.system) return;
    final now = _now();
    if (now - (_typingSentAt[channel.key] ?? 0) < 4000) return;
    _typingSentAt[channel.key] = now;
    _quiet(_api.post('/api/chat/typing', {'channelType': channel.kind.name, 'targetId': channel.targetId, 'typingType': rcText}));
  }

  /// Clears the unread badge of a channel. (The server keeps read state per channel, so the ids are not sent.)
  void markRead(ChatChannel channel, [List<String> messageIds = const []]) {
    if (_token == null) return;
    _quiet(_api.post('/api/chat/read', {'channelType': channel.kind.name, 'targetId': channel.targetId}));
  }

  /// Channel list with unread counts and latest message (inbox badges).
  Future<List<ChannelSummary>> listChannels() async {
    await _session();
    final me = myId;
    final Object? r;
    try {
      r = await _api.get('/api/chat/channels');
    } catch (_) {
      return const [];
    }
    final out = <ChannelSummary>[];
    for (final row in _list(r, 'channels')) {
      final c = asMap(row);
      final channel = channelFromWire(c['channelType'], c['targetId']);
      if (channel == null) continue;
      out.add(ChannelSummary(channel: channel, unread: asInt(c['unread']), latest: messageFromWire(c['latest'], me, channel: channel)));
    }
    return out;
  }

  Future<void> _session() async {
    final f = _connecting;
    if (f == null || _token == null) throw ChatException(-5, 'not connected');
    await f;
  }

  static List<dynamic> _list(Object? r, String key) => r is List ? r : asList(asMap(r)[key]);

  static void _quiet(Future<dynamic> f) => unawaited(f.then<void>((_) {}, onError: (Object _) {}));
}
