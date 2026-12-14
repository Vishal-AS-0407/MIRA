// Voice and video calls on mobile run the web app's call layer in a WebView: the app hosts
// web/src/call/embed.tsx, a page with no screens of its own that signs in as this user, does the WebRTC call and
// its signalling over its own connection to the MIRA server, and draws the call screens (incoming, ringing, in
// call, ended) only while a call is on. The Flutter chat engine takes no part in calls. The WebView stays loaded
// while signed in, so incoming calls ring whenever the app is open.
//
// Bridge (see embed.tsx): Flutter → page `ccEmbed.signIn(token)`, `ccEmbed.call(json)`, `ccEmbed.hangUp()`,
// `ccEmbed.accept()`, `ccEmbed.signOut()`; page → Flutter on the `CCCall` JavaScript channel: ready / chat (the
// page's own connection state) / call / open messages. A call accepted on the phone's own call screen
// (call_push.dart, while the app was closed) is answered here as soon as the page reports it ringing: see
// [acceptWhenRinging].
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Color;
import 'package:flutter/services.dart' show PlatformException;
import 'package:permission_handler/permission_handler.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';

import '../api/api_client.dart';

/// Where the web app is served. Production serves it from the API's origin; for local work point it at the Vite
/// server. It must be https or localhost (getUserMedia needs a secure context): from the Android emulator use
/// `adb reverse tcp:5173 tcp:5173` and `--dart-define=WEB_BASE=http://localhost:5173`.
const String kWebBase = String.fromEnvironment('WEB_BASE', defaultValue: kApiBase);

class CallPeer {
  const CallPeer({required this.userId, required this.name, this.accent, this.trust, this.sub});
  final String userId;
  final String name;
  final String? accent;
  final int? trust;
  final String? sub;

  Map<String, dynamic> toJson() => {'userId': userId, 'name': name, 'accent': accent, 'trust': trust, 'sub': sub};
}

/// Asks the OS for the microphone (and the camera for video); true when granted.
typedef PermissionAsker = Future<bool> Function({required bool video});

/// Runs tasks one after another. The OS refuses a permission request while another is still open, and a call asks
/// twice in quick succession (as it rings, then again when the page answers and opens the microphone).
class SerialQueue {
  Future<void> _tail = Future<void>.value();

  Future<T> run<T>(Future<T> Function() task) {
    final result = _tail.then((_) => task());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }
}

/// The OS asker: nothing to ask when already granted; a refused or failed request counts as not granted.
Future<bool> askOsPermissions({required bool video}) async {
  final wanted = [Permission.microphone, if (video) Permission.camera];
  try {
    if ((await Future.wait(wanted.map((p) => p.status))).every((s) => s.isGranted)) return true;
    final result = await wanted.request();
    return wanted.every((p) => result[p]?.isGranted ?? false);
  } on PlatformException {
    return false;
  }
}

class CallBridge extends ChangeNotifier {
  CallBridge({this.webBase = kWebBase, this._asker = askOsPermissions, Future<void> Function(String js)? runJs}) : _runJsOverride = runJs;

  final String webBase;
  final PermissionAsker _asker;
  final _asking = SerialQueue();

  /// Runs page JavaScript (the WebView; a fake in tests).
  final Future<void> Function(String js)? _runJsOverride;
  Future<void> _runJs(String js) => _runJsOverride?.call(js) ?? _controller?.runJavaScript(js).catchError((_) {}) ?? Future<void>.value();

  /// How long an Accept from the phone's call screen waits for the call to reach the page (connect + late join).
  static const acceptWindow = Duration(seconds: 45);

  /// A call the user already accepted on the phone's call screen: answer it when it rings here.
  ({String conversationId, DateTime until})? _pendingAccept;
  String? get pendingAccept => _pendingAccept != null && _pendingAccept!.until.isAfter(DateTime.now()) ? _pendingAccept!.conversationId : null;

  /// Conversation of the call on screen (from the page), e.g. to match an accepted push.
  String? conversationId;

  /// Opens a conversation (set by the app once its navigator exists).
  void Function(String conversationId)? onOpenConversation;

  WebViewController? _controller;
  WebViewController? get controller => _controller;

  /// Call phase from the page: idle · outgoing · incoming · connecting · active · ended · notice.
  String phase = 'idle';
  String media = 'audio';
  String chatState = 'idle';
  String availability = 'unknown';

  String? _token;
  bool _pageReady = false;
  String? _sentToken;
  Timer? _retry;

  /// The call screen is showing (the overlay covers the app).
  bool get onScreen => phase != 'idle';

  /// A call is ringing or running (call buttons disabled).
  bool get busy => const {'outgoing', 'incoming', 'connecting', 'active'}.contains(phase);

  bool get signedIn => _token != null;

  /// Signed in: load the page (once) and hand it the session token.
  void signIn(String token) {
    if (_token == token && _controller != null) return;
    _token = token;
    _controller ??= _create();
    _pushToken();
    notifyListeners();
  }

  Future<void> signOut() async {
    _token = null;
    _sentToken = null;
    await _controller?.runJavaScript('window.ccEmbed && window.ccEmbed.signOut()').catchError((_) {});
    phase = 'idle';
    notifyListeners();
  }

  Future<void> call(CallPeer peer, String media, {String? channelId, String? conversationId}) async {
    final c = _controller;
    if (c == null || busy) return;
    if (!await _permissions(video: media == 'video')) {
      // The page explains a refused microphone/camera with its own notice sheet.
    }
    final payload = jsonEncode({'peer': peer.toJson(), 'media': media, 'channelId': channelId, 'conversationId': conversationId});
    await c.runJavaScript('window.ccEmbed && window.ccEmbed.call(${jsonEncode(payload)})');
  }

  Future<void> hangUp() => _runJs('window.ccEmbed && window.ccEmbed.hangUp()');

  /// The user accepted a call on the phone's own call screen: answer it here when it rings (now, if it already is).
  void acceptWhenRinging(String conversationId) {
    _pendingAccept = (conversationId: conversationId, until: DateTime.now().add(acceptWindow));
    if (phase == 'incoming' && this.conversationId == conversationId) _answerPending();
  }

  void _answerPending() {
    _pendingAccept = null;
    unawaited(_runJs('window.ccEmbed && window.ccEmbed.accept()'));
  }

  /// For tests: a message from the page, as the `CCCall` channel delivers it.
  @visibleForTesting
  void handlePageMessage(String raw) => _onMessage(raw);

  WebViewController _create() {
    final PlatformWebViewControllerCreationParams params = WebViewPlatform.instance is WebKitWebViewPlatform
        ? WebKitWebViewControllerCreationParams(allowsInlineMediaPlayback: true, mediaTypesRequiringUserAction: const <PlaybackMediaTypes>{})
        : const PlatformWebViewControllerCreationParams();
    final c = WebViewController.fromPlatformCreationParams(params, onPermissionRequest: _onPermissionRequest);
    c
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0x00000000))
      ..addJavaScriptChannel('CCCall', onMessageReceived: (m) => _onMessage(m.message))
      ..setNavigationDelegate(NavigationDelegate(
        onWebResourceError: (e) {
          if (kDebugMode) debugPrint('[call-web] load error ${e.errorCode} ${e.description}');
          if (e.isForMainFrame ?? true) _scheduleReload();
        },
      ));
    if (kDebugMode) {
      c.setOnConsoleMessage((m) => debugPrint('[call-web] ${m.level.name}: ${m.message}'));
    }
    if (c.platform is AndroidWebViewController) {
      if (kDebugMode) AndroidWebViewController.enableDebugging(true);
      (c.platform as AndroidWebViewController).setMediaPlaybackRequiresUserGesture(false);
    }
    unawaited(c.loadRequest(Uri.parse('$webBase/embed/call')));
    return c;
  }

  // The free Render instance can be asleep on first open: retry the page until it loads.
  void _scheduleReload() {
    _pageReady = false;
    _retry?.cancel();
    _retry = Timer(const Duration(seconds: 10), () {
      if (_token != null) unawaited(_controller?.loadRequest(Uri.parse('$webBase/embed/call')));
    });
  }

  void _pushToken() {
    final t = _token;
    final c = _controller;
    if (t == null || c == null || !_pageReady || _sentToken == t) return;
    _sentToken = t;
    unawaited(c.runJavaScript('window.ccEmbed && window.ccEmbed.signIn(${jsonEncode(t)})').catchError((_) {}));
  }

  void _onMessage(String raw) {
    if (kDebugMode) debugPrint('[call-bridge] $raw');
    Map<String, dynamic> m;
    try {
      m = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return;
    }
    switch (m['type']) {
      case 'ready':
        _pageReady = true;
        _sentToken = null; // a reloaded page needs the token again
        _pushToken();
      case 'chat':
        chatState = '${m['state']}';
        notifyListeners();
      case 'call':
        final next = '${m['phase']}';
        media = '${m['media'] ?? 'audio'}';
        availability = '${m['availability'] ?? availability}';
        conversationId = m['conversationId'] is String ? m['conversationId'] as String : null;
        if (next == 'incoming' && phase != 'incoming') unawaited(_permissions(video: media == 'video'));
        phase = next;
        if (next == 'incoming' && pendingAccept != null && pendingAccept == conversationId) _answerPending();
        notifyListeners();
      case 'open':
        final id = m['conversationId'];
        if (id is String && id.isNotEmpty) onOpenConversation?.call(id);
    }
  }

  Future<void> _onPermissionRequest(WebViewPermissionRequest request) async {
    final video = request.types.contains(WebViewPermissionResourceType.camera);
    if (kDebugMode) debugPrint('[call-bridge] page asks for ${request.types.map((t) => t.name).join(', ')}');
    if (await _permissions(video: video)) {
      await request.grant();
    } else {
      await request.deny();
    }
  }

  /// Asks the OS for the microphone (and camera) before the page uses them, one request at a time.
  Future<bool> _permissions({required bool video}) => _asking.run(() async {
        final ok = await _asker(video: video);
        if (kDebugMode) debugPrint('[call-bridge] permissions ${video ? 'mic+camera' : 'mic'}: ${ok ? 'granted' : 'refused'}');
        return ok;
      });

  /// For tests: the permission step a call and the page's media request go through.
  @visibleForTesting
  Future<bool> ensurePermissions({required bool video}) => _permissions(video: video);

  @override
  void dispose() {
    _retry?.cancel();
    super.dispose();
  }
}
