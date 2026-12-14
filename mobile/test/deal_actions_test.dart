// Rating card, sample / help sheets and call lines: what they send and what they show.
import 'dart:convert';
import 'dart:io';

import 'package:mira/api/api_client.dart';
import 'package:mira/call/call_line.dart';
import 'package:mira/cards/card_payload.dart';
import 'package:mira/chat/chat_models.dart';
import 'package:mira/chat/translator.dart';
import 'package:mira/i18n/i18n.dart';
import 'package:mira/screens/deal_sheets.dart';
import 'package:mira/theme/tokens.dart';
import 'package:mira/widgets/cards/card_ctx.dart';
import 'package:mira/widgets/cards/rating_card.dart';
import 'package:mira/widgets/ui.dart';
import 'package:mira/widgets/voice_player.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

/// Records every request and answers {ok: true}.
class Recorder {
  final calls = <(String, String, Map<String, dynamic>)>[];
  late final api = ApiClient(
    baseUrl: 'http://test',
    client: MockClient((r) async {
      calls.add((r.method, r.url.path, r.body.isEmpty ? <String, dynamic>{} : Map<String, dynamic>.from(jsonDecode(r.body) as Map)));
      return http.Response('{"ok":true}', 200, headers: {'content-type': 'application/json'});
    }),
  );
}

CardCtx ctxWith(ApiClient api, {Set<String> rated = const {}, void Function()? refresh}) => CardCtx(
      myUserId: 'u_me',
      myBusinessId: 'b_me',
      lang: 'en',
      api: api,
      chip: (_, _) async {},
      openDeal: (_, {requirementId, listingId}) async {},
      openConversation: (_) {},
      openResults: (_) {},
      refresh: refresh ?? () {},
      ratedOrders: rated,
    );

/// The real English strings (assets/i18n/en.json), flattened to `namespace.key`.
final Map<String, String> enStrings = {
  for (final ns in (jsonDecode(File('assets/i18n/en.json').readAsStringSync()) as Map<String, dynamic>).entries)
    for (final k in (ns.value as Map<String, dynamic>).entries) '${ns.key}.${k.key}': '${k.value}',
};

Widget host(Widget child) => I18nScope(
      i18n: I18n.fromTables(en: enStrings),
      child: MaterialApp(home: Scaffold(body: SingleChildScrollView(child: child))),
    );

RatingCard ratingPayload() => CardPayload.parse({
      'kind': 'rating',
      'orderId': 'o_1',
      'direction': 'buyer_to_seller',
      'rateeName': 'Lakshmi Garments',
      'questions': [
        {'id': 'quality', 'label': 'Quality'},
        {'id': 'on_time', 'label': 'On time', 'auto': 4.6},
      ],
    }) as RatingCard;

void main() {
  setUp(() => AppFonts.useGoogleFonts = false);

  test('rating payload parses questions and the pre-filled score', () {
    final p = ratingPayload();
    expect(p.rateSeller, isTrue);
    expect(p.questions.map((q) => q.id), ['quality', 'on_time']);
    expect(p.questions.last.auto, 4.6);
  });

  testWidgets('rating card sends scores only once every question and "again" are answered', (tester) async {
    final rec = Recorder();
    var refreshed = 0;
    await tester.pumpWidget(host(RatingCardView(payload: ratingPayload(), ctx: ctxWith(rec.api, refresh: () => refreshed++))));

    Finder submit() => find.byKey(const ValueKey('rating-submit'));
    // On-time is pre-filled (4.6 → 5); quality and "again" are still missing.
    await tester.tap(submit());
    await tester.pump();
    expect(rec.calls, isEmpty);

    await tester.tap(find.descendant(of: find.byKey(const ValueKey('stars:quality')), matching: find.byKey(const ValueKey('star:4'))));
    await tester.tap(find.byKey(const ValueKey('again:true')));
    await tester.pump();
    await tester.tap(submit());
    await tester.pumpAndSettle();

    expect(rec.calls, hasLength(1));
    final (method, path, body) = rec.calls.single;
    expect((method, path), ('POST', '/api/ratings'));
    expect(body['orderId'], 'o_1');
    expect(body['scores'], {'quality': 4, 'on_time': 5});
    expect(body['wouldRepeat'], isTrue);
    expect(refreshed, 1);
    // Done line replaces the form.
    expect(find.byKey(const ValueKey('rating-submit')), findsNothing);
    expect(find.textContaining('Lakshmi Garments'), findsOneWidget);
  });

  testWidgets('an already rated order shows the done line, not the form', (tester) async {
    await tester.pumpWidget(host(RatingCardView(payload: ratingPayload(), ctx: ctxWith(Recorder().api, rated: {'o_1'}))));
    expect(find.byKey(const ValueKey('rating-submit')), findsNothing);
    expect(find.textContaining('Lakshmi Garments'), findsOneWidget);
  });

  testWidgets('sample sheet sends the chosen sizes in size order', (tester) async {
    final rec = Recorder();
    bool? sent;
    await tester.pumpWidget(host(Builder(
      builder: (context) => TextButton(
        onPressed: () async => sent = await showSampleSheet(context, api: rec.api, conversationId: 'deal_1', listingId: 'l_9'),
        child: const Text('open'),
      ),
    )));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('size:S'))); // add S
    await tester.tap(find.byKey(const ValueKey('size:XL'))); // remove XL
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('sample-send')));
    await tester.pumpAndSettle();

    expect(sent, isTrue);
    final (_, path, body) = rec.calls.single;
    expect(path, '/api/samples');
    expect(body, {'conversationId': 'deal_1', 'sizes': ['S', 'M', 'L'], 'note': '', 'listingId': 'l_9'});
  });

  testWidgets('help sheet reports a problem on the open order', (tester) async {
    final rec = Recorder();
    await tester.pumpWidget(host(Builder(
      builder: (context) => TextButton(
        onPressed: () => showHelpSheet(context, api: rec.api, conversationId: 'deal_1', order: {'id': 'o_7', 'code': 'CC-1', 'title': 'Tees'}),
        child: const Text('open'),
      ),
    )));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('reason:problem_damaged')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('help-send')));
    await tester.pumpAndSettle();

    final (_, path, body) = rec.calls.single;
    expect(path, '/api/orders/o_7/event');
    expect(body['type'], 'problem');
    expect(body['payload'], {'reason': 'damaged', 'note': '', 'conversationId': 'deal_1'});
  });

  testWidgets('help sheet without an order hands the chat to the Trade Desk', (tester) async {
    final rec = Recorder();
    await tester.pumpWidget(host(Builder(
      builder: (context) => TextButton(onPressed: () => showHelpSheet(context, api: rec.api, conversationId: 'deal_1'), child: const Text('open')),
    )));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('help-send')));
    await tester.pumpAndSettle();
    final (_, path, body) = rec.calls.single;
    expect(path, '/api/mira/turn');
    expect(body, {'chipId': 'home:human'});
  });

  test('call durations read like the web app', () {
    expect(callDuration(0), '0:00');
    expect(callDuration(151), '2:31');
    expect(callDuration(3723), '1:02:03');
  });

  testWidgets('call lines and inbox previews say what happened', (tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(host(Builder(builder: (c) {
      ctx = c;
      return const SizedBox();
    })));
    expect(callSummary(ctx, {'media': 'audio', 'outcome': 'completed', 'durationSec': 151}), contains('2:31'));
    expect(callSummary(ctx, {'media': 'video', 'outcome': 'declined'}), isNot(contains('2:31')));
    const m = ChatMessage(id: 'm1', channel: ChatChannel.group('g1'), type: ccCall, senderId: 'u', sentAt: 1, mine: false, content: {'media': 'video', 'outcome': 'missed'});
    expect(previewText(m, call: (p) => 'call:${p['outcome']}'), 'call:missed');
  });

  test('message language comes from its script, Latin is left to the engine', () {
    expect(scriptLang('நாளை 500 பீஸ்'), 'ta');
    expect(scriptLang('कल 500 पीस', 'mr'), 'mr');
    expect(scriptLang('కల్ 500'), 'te');
    expect(scriptLang('Thanks for the heads-up'), isNull);
  });

  testWidgets('voice player shows the note length and waits for the upload before playing', (tester) async {
    await tester.pumpWidget(host(const VoicePlayer(url: null, durationMs: 4200)));
    expect(find.text('0:04'), findsOneWidget);
    final button = tester.widget<IconButton>(find.byKey(const ValueKey('voice-play')));
    expect(button.onPressed, isNull); // still uploading
    await tester.pumpWidget(host(const VoicePlayer(url: 'http://test/uploads/voice/a.m4a', durationMs: 4200)));
    expect(tester.widget<IconButton>(find.byKey(const ValueKey('voice-play'))).onPressed, isNotNull);
  });

  testWidgets('FitText shrinks a long word to fit instead of cutting it', (tester) async {
    await tester.pumpWidget(host(SizedBox(width: 80, child: FitText('Wonderfulnesses', style: AppFonts.body(size: 20)))));
    final text = tester.widget<Text>(find.text('Wonderfulnesses'));
    expect(text.style!.fontSize, lessThan(20));
    await tester.pumpWidget(host(SizedBox(width: 300, child: FitText('Short', style: AppFonts.body(size: 20)))));
    expect(tester.widget<Text>(find.text('Short')).style!.fontSize, 20);
  });

  test('a GET that loses the connection is retried once; a POST is not', () async {
    var gets = 0, posts = 0;
    final api = ApiClient(
      baseUrl: 'http://test',
      client: MockClient((r) async {
        if (r.method == 'GET' && ++gets == 1) throw http.ClientException('connection reset');
        if (r.method == 'POST') {
          posts++;
          throw http.ClientException('connection reset');
        }
        return http.Response('{"ok":true}', 200);
      }),
    )..retryDelay = Duration.zero;
    expect(await api.get('/api/orders'), {'ok': true});
    expect(gets, 2);
    await expectLater(api.post('/api/offers', {}), throwsA(isA<ApiException>()));
    expect(posts, 1);
  });
}
