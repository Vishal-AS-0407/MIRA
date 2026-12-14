// App-wide services handed down the tree: API client, session, strings, chat engine, translator.
import 'dart:async';

import 'package:flutter/widgets.dart';

import 'api/api_client.dart';
import 'call/call_bridge.dart';
import 'call/call_push.dart';
import 'chat/chat_engine.dart';
import 'chat/translator.dart';
import 'i18n/i18n.dart';
import 'session/session_store.dart';

class AppServices {
  AppServices({required this.api, required this.session, required this.i18n, required this.engine}) : translator = Translator(api);

  final ApiClient api;
  final SessionStore session;
  final I18n i18n;
  final ChatEngine engine;
  final Translator translator;

  /// Voice / video calls through the web call layer (call/call_bridge.dart).
  final CallBridge calls = CallBridge();

  /// Incoming calls while the app is closed: push token + the phone's own call screen (call/call_push.dart).
  late final CallPushes pushes = CallPushes(api, calls);

  static AppServices of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope missing');
    return scope!.services;
  }

  /// Opens the chat engine's live stream as the signed-in user, with the app's own session token.
  Future<void> ensureChat() {
    final user = session.user;
    final token = session.token;
    if (user == null || token == null) return Future.error(ChatException(-5, 'not signed in'));
    return engine.connect(token: token, userId: user.id);
  }

  Future<void> setLanguage(String lang) async {
    await api.patch('/api/me', {'language': lang});
    await session.updateUser(language: lang);
    await i18n.load(lang);
  }

  Future<void> logout() async {
    await pushes.stop(); // forget this phone's push token while still signed in
    unawaited(calls.signOut());
    unawaited(engine.disconnect());
    await session.logout();
  }
}

class AppScope extends InheritedWidget {
  const AppScope({super.key, required this.services, required super.child});
  final AppServices services;
  @override
  bool updateShouldNotify(AppScope oldWidget) => oldWidget.services != services;
}
