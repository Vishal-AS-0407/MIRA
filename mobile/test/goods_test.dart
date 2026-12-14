// Goods: quantity formatting (same as shared/sc/units.ts formatQty) and who checks a record.
import 'package:mira/goods/goods_format.dart';
import 'package:mira/screens/goods_record_screen.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> record({required String action, required String from, required String to, required String recorder, bool cancelled = false}) => {
      'action': action,
      'from': {'k': 'b', 'id': from},
      'to': {'k': 'b', 'id': to},
      'recorder': recorder,
      'cancelled': cancelled,
    };

void main() {
  test('quantities read like the web: grams → kg, cm → m, pieces with Indian grouping', () {
    expect(goodsQty(10000, 'mass'), '10 kg');
    expect(goodsQty(1250, 'mass'), '1.25 kg');
    expect(goodsQty(198640, 'mass'), '198.6 kg');
    expect(goodsQty(1250, 'length'), '12.5 m');
    expect(goodsQty(120000, 'count'), '1,20,000 pcs');
    expect(goodsQty(50, 'count'), '50 pcs');
  });

  test('the receiver confirms goods sent for work, the owner confirms a return the job worker recorded', () {
    expect(recordCheckEndpoint(record(action: 'send_for_work', from: 'b_ravi', to: 'b_lakshmi', recorder: 'b_ravi'), 'b_lakshmi'), 'confirm');
    expect(recordCheckEndpoint(record(action: 'return_from_work', from: 'b_lakshmi', to: 'b_ravi', recorder: 'b_lakshmi'), 'b_ravi'), 'confirm');
  });

  test('the job worker gives its own figure on a return the owner recorded', () {
    expect(recordCheckEndpoint(record(action: 'return_from_work', from: 'b_lakshmi', to: 'b_ravi', recorder: 'b_ravi'), 'b_lakshmi'), 'sender-figure');
  });

  test('nothing to check on my own records, undone records, or records I am not part of', () {
    expect(recordCheckEndpoint(record(action: 'send_for_work', from: 'b_ravi', to: 'b_lakshmi', recorder: 'b_ravi'), 'b_ravi'), isNull);
    expect(recordCheckEndpoint(record(action: 'send_for_work', from: 'b_ravi', to: 'b_lakshmi', recorder: 'b_ravi', cancelled: true), 'b_lakshmi'), isNull);
    expect(recordCheckEndpoint(record(action: 'send_for_work', from: 'b_ravi', to: 'b_lakshmi', recorder: 'b_ravi'), 'b_amit'), isNull);
  });

  test('confirm figures go in the display unit of their dimension', () {
    expect(unitFor('mass'), 'kg');
    expect(unitFor('length'), 'm');
    expect(unitFor('count'), 'pcs');
  });
}
