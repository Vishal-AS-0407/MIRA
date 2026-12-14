// Goods recording on the phone: the request bodies match the server's schemas (server/src/sc/records.ts,
// trade.ts), the unit and balance maths match shared/sc, and the forms work end to end against a fake API —
// Record → Send for work → Save → Undo; Sell from stock with too little stock → Record anyway; Got back from work.
import 'package:mira/api/api_client.dart';
import 'package:mira/goods/goods_models.dart';
import 'package:mira/goods/record_body.dart';
import 'package:mira/goods/record_kinds.dart';
import 'package:mira/screens/goods_receive_first_screen.dart';
import 'package:mira/screens/goods_screen.dart';
import 'package:mira/screens/goods_trade_screen.dart';
import 'package:mira/theme/tokens.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_app.dart';

const party = Party(k: 'c', id: 'ct_1', name: 'Murugan Dyeing');
final spec = ResolvedSpec(spec: const Spec(id: 'sp_1', materialTypeId: 'mt_knit_fabric', attrs: {'state': 'grey'}, label: 'Grey single jersey'), dim: 'mass', units: const ['kg', 'g', 'rolls']);
StockRow row({String id = 'h_1', String? placeId, Map<String, dynamic>? withParty}) =>
    StockRow(id: id, spec: spec.spec, dim: 'mass', units: const ['kg', 'rolls'], lot: 'K-221', grade: 'A', placeId: placeId, qty: 120000, withParty: withParty, withName: withParty == null ? null : 'Arul');

/// Id of the first row of a fixture list (e.g. the first recent material in sc_specs).
String first(String key, [String list = '']) {
  final m = fx[key] as Map;
  return ((list.isEmpty ? m.values.firstWhere((v) => v is List && v.isNotEmpty) : m[list]) as List).first['id'] as String;
}

String get firstPartyId => ((fx['sc_parties'] as Map)['parties'] as List).first['ref']['id'] as String;

void main() {
  group('request bodies', () {
    test('send for work: party, work, lines with lot and their figure; rate only for the owner', () {
      final line = RecordLine(spec: spec, qty: '120.5', unit: 'kg', lot: ' K-221 ', theyFigure: '119');
      final b = sendBody(to: party, processKey: 'dyeing', lines: [line], clientId: 'mabc12345', expectedAt: '2026-12-09', dc: '0412', rate: '42.5', owner: true);
      expect(b['to'], {'k': 'c', 'id': 'ct_1'});
      expect(b['process_key'], 'dyeing');
      expect(b['lines'], [
        {'spec_id': 'sp_1', 'qty': 120.5, 'unit': 'kg', 'lot': 'K-221', 'they_got': 119.0},
      ]);
      expect(b['expected_at'], '2026-12-09');
      expect(b['dc_no'], '0412');
      expect(b['rate_paise'], 4250);
      expect(b.containsKey('note'), isFalse);
      expect(sendBody(to: party, processKey: 'dyeing', lines: [line], clientId: 'mabc12345', rate: '42.5').containsKey('rate_paise'), isFalse);
      final anyway = sendBody(to: party, processKey: 'dyeing', lines: [line], clientId: 'mabc12345', untrackedReason: 'bought before the app');
      expect(anyway['allow_untracked'], isTrue);
      expect(anyway['untracked_reason'], 'bought before the app');
    });

    test('sell from stock names the holding and where it is; buy names the material and their bill figure', () {
      final sell = tradeBody(kind: 'sell', clientId: 'mabc12345', party: party, lines: [RecordLine(holding: row(placeId: 'pl_1'), qty: '10', unit: 'kg')]);
      expect(sell['from_place_id'], 'pl_1');
      expect(sell['lines'], [
        {'spec_id': 'sp_1', 'qty': 10.0, 'unit': 'kg', 'grade': 'A', 'holding_id': 'h_1', 'lot': 'K-221'},
      ]);
      final collect = tradeBody(kind: 'collect', clientId: 'mabc12345', party: party, lines: [RecordLine(holding: row(withParty: {'k': 'c', 'id': 'ct_9'}), qty: '5', unit: 'kg')]);
      expect(collect['from_party'], {'k': 'c', 'id': 'ct_9'});
      expect(collect.containsKey('from_place_id'), isFalse);
      final buy = tradeBody(kind: 'buy', clientId: 'mabc12345', party: party, toPlaceId: 'pl_2', lines: [RecordLine(spec: spec, qty: '50', unit: 'kg', grade: 'B', theyFigure: '51')]);
      expect(buy['to_place_id'], 'pl_2');
      expect(buy['lines'], [
        {'spec_id': 'sp_1', 'qty': 50.0, 'unit': 'kg', 'grade': 'B', 'they_sent': 51.0},
      ]);
      expect(tradeBody(kind: 'sample', clientId: 'mabc12345', returnableUntil: '2026-12-20', lines: const []).containsKey('returnable_until'), isFalse);
      expect(tradeBody(kind: 'returnable_sample', clientId: 'mabc12345', returnableUntil: '2026-12-20', lines: const [])['returnable_until'], '2026-12-20');
    });

    test('got back and received first', () {
      final back = gotBackBody(line: RecordLine(spec: spec, qty: '98', unit: 'kg', grade: 'B', theyFigure: '99'), clientId: 'mabc12345', last: true, rolls: '4', rate: 150);
      expect(back['last'], isTrue);
      expect(back['rate_paise'], 150);
      expect(back['lines'], [
        {'spec_id': 'sp_1', 'qty': 98.0, 'unit': 'kg', 'grade': 'B', 'rolls': 4, 'they_sent': 99.0},
      ]);
      final rf = receiveFirstBody(from: party, processKey: 'stitching', line: RecordLine(spec: spec, qty: '3', unit: 'kg'), clientId: 'mabc12345', dc: ' ');
      expect(rf['from'], {'k': 'c', 'id': 'ct_1'});
      expect(rf.containsKey('dc_no'), isFalse);
    });

    test('client ids fit the server (8–40 characters) and differ', () {
      final a = newClientId(), b = newClientId();
      expect(a.length, inInclusiveRange(8, 40));
      expect(a, isNot(b));
    });
  });

  group('units and balance', () {
    test('toBase converts to grams, pieces and centimetres; refuses another dimension', () {
      expect(toBase(1.25, 'kg', 'mass'), 1250);
      expect(toBase(2, 'dozen', 'count'), 24);
      expect(toBase(12.5, 'm', 'length'), 1250);
      expect(toBase(1, 'kg', 'count'), isNull);
      expect(pickableUnits(['kg', 'g', 'rolls', 'cones']), ['kg', 'g']);
    });

    test('pending after a return: losing work scales outputs back up by the usual loss', () {
      // 100 kg sent for knitting (2 % loss): 49 kg back ≈ 50 kg of yarn used, so about 50 kg still there.
      expect(approxPending(issued: 100000, outputs: 49000, lossNormPct: 2, dim: 'mass').pending, 50000);
      expect(approxPending(issued: 100000, outputs: 98000, lossNormPct: 2, dim: 'mass').complete, isTrue);
      expect(approxPending(issued: 500, outputs: 200, lossNormPct: 0, dim: 'count').pending, 300);
    });

    test('a 409 "negative" answer reads as short stock; anything else does not', () {
      final e = ApiException(409, ApiErrorKind.client, 'less in stock', {
        'code': 'negative',
        'lines': [
          {'index': 0, 'available': 1000, 'needed': 5000, 'dim': 'mass'},
        ],
      });
      final s = shortStockFrom(e)!;
      expect((s.available, s.needed, s.dim), (1000.0, 5000.0, 'mass'));
      expect(shortStockFrom(ApiException(409, ApiErrorKind.client, 'x', {'code': 'they_record'})), isNull);
      expect(errorCode(ApiException(409, ApiErrorKind.client, 'x', {'code': 'they_record'})), 'they_record');
    });

    test('stock to pick from: collect → kept with that party; move → at my places', () {
      final stock = [row(id: 'mine'), row(id: 'with_arul', withParty: {'k': 'c', 'id': 'ct_1'}), row(id: 'with_other', withParty: {'k': 'c', 'id': 'ct_2'})];
      expect(tradeChoices(RecordKind.collect, stock, party).map((r) => r.id), ['with_arul']);
      expect(tradeChoices(RecordKind.collect, stock, null), isEmpty);
      expect(tradeChoices(RecordKind.move, stock, null).map((r) => r.id), ['mine']);
      expect(tradeChoices(RecordKind.sell, stock, party).length, 3);
    });
  });

  group('forms', () {
    setUp(() {
      AppFonts.useGoogleFonts = false;
      SharedPreferences.setMockInitialValues({});
    });

    Future<void> tap(WidgetTester tester, String key) async {
      final f = find.byKey(ValueKey(key));
      await tester.ensureVisible(f.first);
      await tester.pump();
      await tester.tap(f.first);
      await frames(tester);
    }

    Future<void> type(WidgetTester tester, String key, String text) async {
      final f = find.byKey(ValueKey(key));
      await tester.ensureVisible(f.first);
      await tester.enterText(find.descendant(of: f.first, matching: find.byType(EditableText)), text);
      await frames(tester, 2);
    }

    void tallPhone(WidgetTester tester) {
      tester.view.physicalSize = const Size(400, 860) * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
    }

    testWidgets('Record → Send for work → Save sends the record, then Undo takes it back', (tester) async {
      tallPhone(tester);
      final log = <SentRequest>[];
      final api = fakeApi(
        log: log,
        override: (r) => switch ((r.method, r.url.path)) {
          ('POST', '/api/sc/movements/send') => json({
              'movement': {'id': 'mv_new'},
              'undo_until': DateTime.now().millisecondsSinceEpoch + 600000,
            }, 201),
          ('POST', '/api/sc/movements/mv_new/undo') => json({'ok': true}),
          _ => null,
        },
      );
      await tester.pumpWidget(appWith(await signedIn('en', api: api), const GoodsScreen()));
      await frames(tester);

      await tap(tester, 'goods-record');
      await tap(tester, 'record-kind:send');
      expect(find.text('Send for work'), findsWidgets);

      await tap(tester, 'send-party');
      await tap(tester, 'party:$firstPartyId');
      await tap(tester, 'work:dyeing');
      await tap(tester, 'line:0:material');
      await tap(tester, 'spec:${first('sc_specs', 'recent')}');
      await type(tester, 'line:0:qty', '120');
      await tap(tester, 'record-save');

      final sent = log.where((r) => r.method == 'POST' && r.path == '/api/sc/movements/send').single.body as Map;
      expect(sent['process_key'], 'dyeing');
      expect((sent['lines'] as List).single, containsPair('qty', 120.0));
      expect((sent['lines'] as List).single, containsPair('unit', 'pcs')); // first unit of the picked material
      expect((sent['client_id'] as String).length, inInclusiveRange(8, 40));

      // Back on the Goods tab with "Saved…" and Undo.
      expect(find.byKey(const ValueKey('record-saved')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('record-undo')));
      await frames(tester);
      expect(log.where((r) => r.path == '/api/sc/movements/mv_new/undo'), hasLength(1));
    });

    testWidgets('Sell from stock: too little stock → owner gives a reason → Record anyway (as a new record)', (tester) async {
      // A small phone: the short-stock box is under the fold and must scroll into view by itself.
      tester.view.physicalSize = const Size(360, 640) * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final log = <SentRequest>[];
      var tries = 0;
      final api = fakeApi(
        log: log,
        override: (r) {
          if (r.method != 'POST' || r.url.path != '/api/sc/movements/trade') return null;
          tries++;
          return tries == 1
              ? json({
                  'error': 'You have less of this in stock than you are sending.',
                  'code': 'negative',
                  'lines': [
                    {'index': 0, 'available': 1000, 'needed': 5000, 'dim': 'length'},
                  ],
                }, 409)
              : json({
                  'movement': {'id': 'mv_sell'},
                  'undo_until': null,
                }, 201);
        },
      );
      await tester.pumpWidget(appWith(await signedIn('en', api: api), const GoodsTradeScreen(kind: RecordKind.sell, owner: true)));
      await frames(tester);

      await tap(tester, 'trade-party');
      await tap(tester, 'party:$firstPartyId');
      // Three lines from stock make a long form, so the message lands far below the screen.
      final rows = ((fx['sc_stock'] as Map)['rows'] as List).take(3).map((r) => r['id'] as String).toList();
      for (final (i, id) in rows.indexed) {
        await tap(tester, 'trade-pick-stock');
        await tap(tester, 'stock:$id');
        await type(tester, 'line:$i:qty', '50');
      }
      await tester.drag(find.byType(Scrollable).first, const Offset(0, 3000)); // back to the top
      await frames(tester);
      await tap(tester, 'record-save');

      expect(find.byKey(const ValueKey('short-stock')).hitTestable(), findsOneWidget, reason: 'scrolled into view after the refused save');
      expect(find.textContaining('10 m'), findsWidgets); // "You have 10 m in stock; this uses 50 m."
      await type(tester, 'short-reason', 'bought before the app');
      await tap(tester, 'record-anyway');

      final posts = log.where((r) => r.path == '/api/sc/movements/trade').map((r) => r.body as Map).toList();
      expect(posts, hasLength(2));
      expect(posts[1]['allow_untracked'], isTrue);
      expect(posts[1]['untracked_reason'], 'bought before the app');
      expect((posts[1]['lines'] as List).map((l) => l['holding_id']), rows);
      expect(posts[1]['client_id'], isNot(posts[0]['client_id']));
    });

    testWidgets('Received for work: only businesses on MIRA can be the sender (two-sided record)', (tester) async {
      tallPhone(tester);
      final api = fakeApi(
        override: (r) => r.url.path == '/api/sc/parties'
            ? json({
                'parties': [
                  {'ref': {'k': 'c', 'id': 'ct_1'}, 'name': 'Murugan Dyeing', 'kind': 'contact', 'sub': null, 'onMira': false},
                  {'ref': {'k': 'b', 'id': 'b_1'}, 'name': 'Priya Stitching', 'kind': 'business', 'sub': null, 'onMira': true},
                ],
              })
            : null,
      );
      await tester.pumpWidget(appWith(await signedIn('en', api: api), const GoodsReceiveFirstScreen()));
      await frames(tester);
      await tap(tester, 'rf-party');
      expect(find.byKey(const ValueKey('party:b_1')), findsOneWidget);
      expect(find.byKey(const ValueKey('party:ct_1')), findsNothing);
      expect(find.byKey(const ValueKey('party-add')), findsNothing, reason: 'a new contact is never on MIRA');
    });

    testWidgets('Record → Got back from work: pick the job, say what came back, answer "anything else?", Save', (tester) async {
      tallPhone(tester);
      final log = <SentRequest>[];
      final api = fakeApi(
        log: log,
        override: (r) => r.method == 'POST' && r.url.path.endsWith('/return')
            ? json({
                'movement': {'id': 'mv_back'},
                'undo_until': DateTime.now().millisecondsSinceEpoch + 600000,
              }, 201)
            : null,
      );
      await tester.pumpWidget(appWith(await signedIn('en', api: api), const GoodsScreen()));
      await frames(tester);

      await tap(tester, 'goods-record');
      await tap(tester, 'record-kind:got_back');
      final jobId = first('sc_coming', 'rows');
      await tap(tester, 'job:$jobId');
      expect(find.text('Got back from work'), findsWidgets);

      await tap(tester, 'back-material');
      await tap(tester, 'spec:${first('sc_specs', 'recent')}');
      await type(tester, 'back:qty', '200');
      await tap(tester, 'back-grade:B');
      await tap(tester, 'back-last:true');
      await tap(tester, 'record-save');

      final sent = log.where((r) => r.method == 'POST' && r.path == '/api/sc/jobs/$jobId/return').single.body as Map;
      expect(sent['last'], isTrue);
      expect((sent['lines'] as List).single, allOf(containsPair('qty', 200.0), containsPair('grade', 'B')));
      expect(find.byKey(const ValueKey('record-saved')), findsOneWidget);
    });
  });
}
