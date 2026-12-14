// Shared test support: recorded API answers (fixtures/api.json), a fake API client that also logs what the app
// sent, a signed-in AppServices, and real fonts so text measures like on a phone.
import 'dart:convert';
import 'dart:io';

import 'package:mira/api/api_client.dart';
import 'package:mira/app_services.dart';
import 'package:mira/chat/chat_engine.dart';
import 'package:mira/i18n/i18n.dart';
import 'package:mira/session/session_store.dart';
import 'package:mira/theme/app_theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

final Map<String, dynamic> fx = jsonDecode(File('test/fixtures/api.json').readAsStringSync()) as Map<String, dynamic>;

Map<String, String> strings(String lang) => {
      for (final ns in (jsonDecode(File('assets/i18n/$lang.json').readAsStringSync()) as Map<String, dynamic>).entries)
        for (final k in (ns.value as Map<String, dynamic>).entries) '${ns.key}.${k.key}': '${k.value}',
    };

/// One request the app made (for asserting what a form sent).
class SentRequest {
  SentRequest(this.method, this.path, this.body);
  final String method;
  final String path;
  final Object? body;
}

/// Answers the app's requests from the fixtures. [override] may answer a request first (return null to fall
/// through); every request is appended to [log].
ApiClient fakeApi({http.Response? Function(http.Request r)? override, List<SentRequest>? log}) => ApiClient(
      baseUrl: 'http://test',
      client: MockClient((r) async {
        log?.add(SentRequest(r.method, r.url.path, r.body.isEmpty ? null : jsonDecode(r.body)));
        final custom = override?.call(r);
        if (custom != null) return custom;
        final p = r.url.path;
        final body = switch (p) {
          '/api/me' => fx['me'],
          '/api/requirements' => fx['requirements'],
          '/api/orders' => fx['orders'],
          '/api/demo-accounts' => fx['demo_accounts'],
          '/api/sc/home' => fx['sc_home'],
          '/api/sc/goods/out' => fx['sc_out'],
          '/api/sc/goods/coming' => fx['sc_coming'],
          '/api/sc/goods/in' => fx['sc_in'],
          '/api/sc/templates' => fx['sc_templates'],
          '/api/sc/specs' => fx['sc_specs'],
          '/api/sc/specs/resolve' => fx['sc_resolve'],
          '/api/sc/parties' => fx['sc_parties'],
          '/api/sc/stock' => fx['sc_stock'],
          '/api/sc/places' => fx['sc_places'],
          _ when p.startsWith('/api/sc/jobs/') => fx['sc_job'],
          _ when p.startsWith('/api/requirements/') => fx['requirement'],
          _ when p.startsWith('/api/businesses/') => fx['business'],
          _ when p.startsWith('/api/sc/movements/') => fx['sc_movement'],
          _ => <String, dynamic>{},
        };
        return http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json; charset=utf-8'});
      }),
    );

Future<AppServices> signedIn(String lang, {ApiClient? api}) async {
  api ??= fakeApi();
  final session = SessionStore(api);
  final me = Map<String, dynamic>.from(fx['me'] as Map);
  me['user'] = {...(me['user'] as Map), 'language': lang};
  await session.apply(me, newToken: 'test-token');
  return AppServices(api: api, session: session, i18n: I18n.fromTables(en: strings('en'), current: strings(lang), lang: lang), engine: fakeEngine(api));
}

/// A chat engine on the fake API. Widget tests have no live stream: it is refused at once (409, as a server on
/// another chat provider answers), so no retry timer is left running when a test ends.
ChatEngine fakeEngine(ApiClient api) => ChatEngine(api: api, streamClient: () => MockClient((_) async => http.Response('', 409)));

/// Real fonts so text measures like on a phone (the default test font draws every glyph as a full square):
/// Roboto and Material icons from the Flutter SDK, plus a Tamil font when this machine has one.
Future<bool> loadFonts() async {
  final root = Platform.environment['FLUTTER_ROOT'] ?? '';
  final material = '$root/bin/cache/artifacts/material_fonts';
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final f in files.where((f) => File(f).existsSync())) {
      loader.addFont(Future.value(ByteData.sublistView(File(f).readAsBytesSync())));
    }
    await loader.load();
  }

  await load('Roboto', ['$material/Roboto-Regular.ttf', '$material/Roboto-Medium.ttf', '$material/Roboto-Bold.ttf']);
  await load('MaterialIcons', ['$material/MaterialIcons-Regular.otf']);
  const tamil = ['/System/Library/Fonts/Supplemental/Tamil Sangam MN.ttc', '/usr/share/fonts/truetype/noto/NotoSansTamil-Regular.ttf'];
  final tamilFont = tamil.where((f) => File(f).existsSync()).toList();
  if (tamilFont.isNotEmpty) await load('Noto Sans Tamil', tamilFont.take(1).toList());
  return tamilFont.isNotEmpty;
}


/// [home] inside the app's scopes and theme, as the app builds it.
Widget appWith(AppServices services, Widget home) => AppScope(
      services: services,
      child: I18nScope(i18n: services.i18n, child: MaterialApp(theme: buildAppTheme(), home: home)),
    );

/// Pumps a few frames: lets fake requests answer and sheets / routes animate (spinners never settle).
Future<void> frames(WidgetTester tester, [int n = 8]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

/// JSON response helper for [fakeApi] overrides.
http.Response json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});
