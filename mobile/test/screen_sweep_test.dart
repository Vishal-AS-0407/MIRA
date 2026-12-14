// Screen sweep: renders the main screens with recorded API data (test/fixtures/api.json) on a small phone
// (360 × 640) in English and Tamil (long words), at normal and large text, and checks what a tester would:
//   - nothing overflows its box (a RenderFlex overflow fails the test),
//   - every tap target is at least 44 × 44 (iOS guideline) and has a label (screen readers).
// Screens that need a live chat server (chats) are covered by the device tests in docs/TESTING.md.
import 'package:mira/app_services.dart';
import 'package:mira/i18n/i18n.dart';
import 'package:mira/screens/compare_screen.dart';
import 'package:mira/goods/record_kinds.dart';
import 'package:mira/screens/goods_got_back_screen.dart';
import 'package:mira/screens/goods_receive_first_screen.dart';
import 'package:mira/screens/goods_record_screen.dart';
import 'package:mira/screens/goods_screen.dart';
import 'package:mira/screens/goods_send_screen.dart';
import 'package:mira/screens/goods_trade_screen.dart';
import 'package:mira/screens/home_screen.dart';
import 'package:mira/screens/language_screen.dart';
import 'package:mira/screens/login_screen.dart';
import 'package:mira/screens/orders_screen.dart';
import 'package:mira/screens/profile_screen.dart';
import 'package:mira/screens/results_screen.dart';
import 'package:mira/screens/storefront_screen.dart';
import 'package:mira/cards/card_payload.dart';
import 'package:mira/theme/app_theme.dart';
import 'package:mira/theme/tokens.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_app.dart';

List<MatchCardData> singles() {
  final results = (fx['requirement'] as Map)['results'] as Map;
  return [...(results['singles'] as List), ...(results['mto'] as List? ?? const [])].map((j) => MatchCardData.fromJson(Map<String, dynamic>.from(j as Map))).toList();
}

final screens = <String, Widget Function()>{
  'login': () => const LoginScreen(),
  'language': () => const LanguageScreen(),
  'home': () => Scaffold(body: HomeScreen(onOpenChats: () {})), // a tab inside the shell's Scaffold
  'results': () => const ResultsScreen(requirementId: 'r_1'),
  'compare': () => CompareScreen(cards: singles(), unit: 'piece', qty: 500, requirementId: 'r_1'),
  'storefront': () => const StorefrontScreen(businessId: 'b_lakshmi'),
  'orders': () => const OrdersScreen(),
  'profile': () => const ProfileScreen(),
  'goods': () => const GoodsScreen(),
  'goods record': () => const GoodsRecordScreen(movementId: 'mv_1'),
  'goods send': () => const GoodsSendScreen(owner: true),
  'goods got back': () => const GoodsGotBackScreen(jobId: 'jb_1', owner: true),
  'goods receive first': () => const GoodsReceiveFirstScreen(),
  for (final k in [RecordKind.sell, RecordKind.buy, RecordKind.returnableSample, RecordKind.move]) 'goods ${k.wire}': () => GoodsTradeScreen(kind: k, owner: true),
};

void main() {
  var hasTamilFont = false;
  setUpAll(() async => hasTamilFont = await loadFonts());
  setUp(() {
    AppFonts.useGoogleFonts = false;
    SharedPreferences.setMockInitialValues({});
  });

  for (final lang in ['en', 'ta']) {
    for (final textScale in [1.0, 1.3]) {
      for (final entry in screens.entries) {
        testWidgets('${entry.key} · $lang · text ×$textScale: fits a small phone, tap targets ≥ 44 and labelled', (tester) async {
          tester.view.physicalSize = const Size(360, 640) * 3;
          tester.view.devicePixelRatio = 3;
          addTearDown(tester.view.reset);
          final services = await signedIn(lang);
          final handle = tester.ensureSemantics();

          await tester.pumpWidget(AppScope(
            services: services,
            child: I18nScope(
              i18n: services.i18n,
              child: MaterialApp(
                theme: buildAppTheme(),
                builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)), child: child!),
                home: entry.value(),
              ),
            ),
          ));
          // Let the fake requests answer and the lists build (spinners never settle, so pump a few frames).
          for (var i = 0; i < 6; i++) {
            await tester.pump(const Duration(milliseconds: 120));
          }

          final error = tester.takeException();
          // Without a Tamil font, Tamil glyphs are drawn as squares and every row looks too wide: skip only that check.
          if (lang == 'en' || hasTamilFont) expect(error, isNull, reason: 'layout error on ${entry.key} ($lang, ×$textScale)');
          await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          handle.dispose();
        });
      }
    }
  }
}
