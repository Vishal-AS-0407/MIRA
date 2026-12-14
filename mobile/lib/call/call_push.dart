// Incoming calls while the app is closed or in the background. The caller's call layer asks the server to ring this
// user's devices (server/src/push/calls.ts); the push wakes the phone, which shows its own incoming-call screen
// (Android: a full-screen call notification; iOS: CallKit). On Accept the app opens, the call layer connects and
// answers the waiting call by itself as soon as it rings there (CallBridge.acceptWhenRinging).
//
// Transport: Android uses Firebase Cloud Messaging (data messages; the app is configured with --dart-define values
// from the Firebase console, see [firebaseOptions]); iOS uses PushKit VoIP pushes, handled natively in
// ios/Runner/AppDelegate.swift (iOS requires the CallKit call to be reported there). Without that configuration
// this file does nothing and calls ring only while the app is open, as before.
import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_callkit_incoming/entities/entities.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/api_client.dart';
import '../api/json.dart';
import '../i18n/i18n.dart';
import 'call_bridge.dart';

/// Firebase options for Android pushes, from the Firebase console (Project settings → your Android app):
///   --dart-define=FIREBASE_API_KEY=… --dart-define=FIREBASE_APP_ID=… --dart-define=FIREBASE_SENDER_ID=…
///   --dart-define=FIREBASE_PROJECT_ID=…
/// Null when any is missing: no Firebase, no pushes.
FirebaseOptions? get firebaseOptions {
  const apiKey = String.fromEnvironment('FIREBASE_API_KEY');
  const appId = String.fromEnvironment('FIREBASE_APP_ID');
  const senderId = String.fromEnvironment('FIREBASE_SENDER_ID');
  const projectId = String.fromEnvironment('FIREBASE_PROJECT_ID');
  if (apiKey.isEmpty || appId.isEmpty || senderId.isEmpty || projectId.isEmpty) return null;
  return const FirebaseOptions(apiKey: apiKey, appId: appId, messagingSenderId: senderId, projectId: projectId);
}

/// How long the phone's call screen rings before it gives up.
const ringMillis = 45000;

/// A call push (server/src/push/senders.ts `CallPush`).
class CallPushData {
  const CallPushData({required this.type, required this.callId, required this.uuid, required this.conversationId, required this.media, required this.fromName, required this.fromUserId, this.reason});

  /// Null unless [data] is a complete call push.
  static CallPushData? tryParse(Map<dynamic, dynamic> data) {
    final type = '${data['type'] ?? ''}';
    final uuid = '${data['uuid'] ?? ''}';
    final conv = '${data['conversationId'] ?? ''}';
    if ((type != 'call' && type != 'call_cancel') || uuid.isEmpty || conv.isEmpty) return null;
    return CallPushData(
      type: type,
      callId: '${data['callId'] ?? ''}',
      uuid: uuid,
      conversationId: conv,
      media: data['media'] == 'video' ? 'video' : 'audio',
      fromName: '${data['fromName'] ?? ''}'.trim().isEmpty ? 'MIRA' : '${data['fromName']}',
      fromUserId: '${data['fromUserId'] ?? ''}',
      reason: data['reason'] is String ? data['reason'] as String : null,
    );
  }

  final String type;
  final String callId;
  final String uuid;
  final String conversationId;
  final String media;
  final String fromName;
  final String fromUserId;
  final String? reason;

  bool get isCall => type == 'call';

  /// The phone's call screen for this call, in the app's language ([t] looks up `call.*` strings).
  CallKitParams toCallKit(String Function(String key) t) => CallKitParams(
        id: uuid,
        nameCaller: fromName,
        appName: 'MIRA',
        handle: t(media == 'video' ? 'call.incoming_video' : 'call.incoming_voice'),
        type: media == 'video' ? 1 : 0,
        duration: ringMillis,
        extra: {'conversationId': conversationId, 'callId': callId, 'fromUserId': fromUserId, 'media': media},
        // A missed call stays as a notification; no "Call back" button (the app calls from the deal chat).
        missedCallNotification: NotificationParams(showNotification: true, isShowCallback: false, subtitle: t(media == 'video' ? 'call.missed_video' : 'call.missed_voice')),
        android: AndroidParams(
          isCustomNotification: true,
          isShowLogo: false,
          backgroundColor: '#13203B', // navy, as the web call screen
          actionColor: '#1F8C73',
          textColor: '#FFFFFF',
          textAccept: t('call.accept'),
          textDecline: t('call.decline'),
          incomingCallNotificationChannelName: t('call.incoming_voice'),
          missedCallNotificationChannelName: t('call.missed_voice'),
          isShowFullLockedScreen: true,
        ),
        // The call's audio runs in the web call layer (WebKit WebRTC), which sets up its own audio session.
        ios: const IOSParams(handleType: 'generic', supportsVideo: true, maximumCallGroups: 1, maximumCallsPerCallGroup: 1, supportsHolding: false, supportsDTMF: false, configureAudioSession: false),
      );
}

/// Conversation of a call on the phone's call screen (from the push's extra).
String? conversationOf(CallKitParams p) {
  final c = p.extra?['conversationId'];
  return c is String && c.isNotEmpty ? c : null;
}

/// `call.*` strings in the signed-in user's language, readable without the app's widgets (background isolate).
Future<String Function(String)> _callStrings() async {
  var lang = 'en';
  try {
    final prefs = await SharedPreferences.getInstance();
    final user = prefs.getString('cc_user');
    if (user != null) lang = asStr(asMap(jsonDecode(user))['language'], 'en');
  } catch (_) {}
  final i18n = I18n();
  await i18n.load(lang);
  return i18n.t;
}

/// Shows (or takes away) the phone's call screen for a push. Safe to call from any isolate.
Future<void> handleCallPush(Map<dynamic, dynamic> data) async {
  final p = CallPushData.tryParse(data);
  if (p == null) return;
  if (!p.isCall) return FlutterCallkitIncoming.endCall(p.uuid);
  await FlutterCallkitIncoming.showCallkitIncoming(p.toCallKit(await _callStrings()));
}

/// FCM entry point while the app is in the background or closed (a separate isolate).
@pragma('vm:entry-point')
Future<void> firebaseBackgroundHandler(RemoteMessage message) async {
  WidgetsFlutterBinding.ensureInitialized();
  final options = firebaseOptions;
  if (options != null && Firebase.apps.isEmpty) await Firebase.initializeApp(options: options);
  await handleCallPush(message.data);
}

/// Before runApp: lets FCM wake the app for calls (Android, when configured).
Future<void> initCallPushes() async {
  final options = firebaseOptions;
  if (kIsWeb || !Platform.isAndroid || options == null) return;
  try {
    await Firebase.initializeApp(options: options);
    FirebaseMessaging.onBackgroundMessage(firebaseBackgroundHandler);
  } catch (e) {
    debugPrint('[call-push] Firebase not started: $e');
  }
}

/// While signed in: registers this phone's push token and turns Accept on the phone's call screen into an answered
/// call in the call layer.
class CallPushes {
  CallPushes(this.api, this.bridge);

  final ApiClient api;
  final CallBridge bridge;
  final _subs = <StreamSubscription<Object?>>[];
  String? _token;
  String _lastPhase = 'idle';
  Timer? _acceptTimeout;

  bool get _fcm => !kIsWeb && Platform.isAndroid && firebaseOptions != null && Firebase.apps.isNotEmpty;
  bool get _voip => !kIsWeb && Platform.isIOS;

  Future<void> start() async {
    if (_subs.isNotEmpty || kIsWeb || !(Platform.isAndroid || Platform.isIOS)) return;
    _subs.add(FlutterCallkitIncoming.onEvent.listen(_onEvent));
    bridge.addListener(_syncCallScreen);
    // Accepted on the call screen before the app (and this listener) was up: a cold start from a push.
    for (final c in await FlutterCallkitIncoming.activeCalls().catchError((Object _) => <CallKitParams>[])) {
      final conv = conversationOf(c);
      if (c.isAccepted && conv != null) bridge.acceptWhenRinging(conv);
    }
    if (_fcm) {
      final m = FirebaseMessaging.instance;
      await FlutterCallkitIncoming.requestNotificationPermission({'title': '', 'rationaleMessagePermission': '', 'postNotificationMessageRequired': ''}).catchError((Object _) => false);
      // The token arrives on onRegistered (now, and again whenever FCM rotates it).
      _subs.add(m.onRegistered.listen((t) => _register(t, 'android', 'fcm')));
      await m.register().catchError((Object e) => debugPrint('[call-push] FCM register failed: $e'));
      // In the foreground the call layer rings by itself; only a "stop ringing" matters here.
      _subs.add(FirebaseMessaging.onMessage.listen((msg) {
        final p = CallPushData.tryParse(msg.data);
        if (p != null && !p.isCall) unawaited(FlutterCallkitIncoming.endCall(p.uuid));
        if (p != null && p.isCall && !bridge.signedIn) unawaited(handleCallPush(msg.data));
      }));
    }
    if (_voip) {
      final token = await FlutterCallkitIncoming.getDevicePushTokenVoIP().catchError((Object _) => null);
      if (token is String && token.isNotEmpty) await _register(token, 'ios', 'voip');
    }
  }

  Future<void> stop() async {
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    bridge.removeListener(_syncCallScreen);
    _acceptTimeout?.cancel();
    final t = _token;
    _token = null;
    if (t != null) await api.delete('/api/devices/${Uri.encodeComponent(t)}').catchError((Object _) => null);
  }

  Future<void> _register(String token, String platform, String kind) async {
    _token = token;
    try {
      await api.post('/api/devices', {'token': token, 'platform': platform, 'kind': kind});
    } catch (e) {
      debugPrint('[call-push] token not registered: $e');
    }
  }

  void _onEvent(CallEvent? e) {
    switch (e) {
      case CallEventActionCallAccept(:final callKitParams):
        final conv = conversationOf(callKitParams);
        if (conv != null) bridge.acceptWhenRinging(conv);
        // The caller may have hung up before this phone connected: then no call arrives and the screen must go.
        _acceptTimeout?.cancel();
        _acceptTimeout = Timer(CallBridge.acceptWindow, () {
          if (bridge.phase == 'idle') unawaited(FlutterCallkitIncoming.endAllCalls().catchError((Object _) {}));
        });
      case CallEventActionDidUpdateDevicePushTokenVoip():
        if (_voip) unawaited(FlutterCallkitIncoming.getDevicePushTokenVoIP().then((t) => t is String && t.isNotEmpty ? _register(t, 'ios', 'voip') : null));
      default:
        break;
    }
  }

  /// The call layer's call is over: take the phone's call screen (CallKit's call, Android's call notification) away.
  /// Only on that change, so a call still ringing on the phone's screen is never dismissed by an idle update.
  void _syncCallScreen() {
    final phase = bridge.phase;
    if (phase == 'idle' && _lastPhase != 'idle') {
      _acceptTimeout?.cancel();
      unawaited(FlutterCallkitIncoming.endAllCalls().catchError((Object _) {}));
    }
    _lastPhase = phase;
  }
}
