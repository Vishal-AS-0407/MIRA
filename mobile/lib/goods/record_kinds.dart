// What can be recorded from the phone (the Record sheet), mirroring web/src/screens/goods/Goods.tsx:
// goods that went out, goods that came in. "Made here" and stock corrections stay on the web app.
import 'package:material_ui/material_ui.dart';

enum RecordSection { out, came }

enum RecordKind {
  send('send', RecordSection.out, 'goods_rec.send', 'goods_rec.send_hint', Icons.arrow_forward_rounded),
  sell('sell', RecordSection.out, 'goods_rec.t_sell', 'goods_rec.h_sell', Icons.arrow_forward_rounded),
  returnToSupplier('return_to_supplier', RecordSection.out, 'goods_rec.t_return_to_supplier', 'goods_rec.h_return_to_supplier', Icons.arrow_forward_rounded),
  sample('sample', RecordSection.out, 'goods_rec.t_sample', 'goods_rec.h_sample', Icons.arrow_forward_rounded),
  returnableSample('returnable_sample', RecordSection.out, 'goods_rec.t_returnable_sample', 'goods_rec.h_returnable_sample', Icons.arrow_forward_rounded),
  move('move', RecordSection.out, 'goods_rec.t_move', 'goods_rec.h_move', Icons.swap_horiz_rounded),
  gotBack('got_back', RecordSection.came, 'goods_rec.got_back', 'goods_rec.got_back_hint', Icons.arrow_downward_rounded),
  receiveFirst('receive_first', RecordSection.came, 'goods_rec.received_first', 'goods_rec.received_first_hint', Icons.arrow_downward_rounded),
  buy('buy', RecordSection.came, 'goods_rec.t_buy', 'goods_rec.h_buy', Icons.arrow_downward_rounded),
  buyerReturned('buyer_returned', RecordSection.came, 'goods_rec.t_buyer_returned', 'goods_rec.h_buyer_returned', Icons.arrow_downward_rounded),
  collect('collect', RecordSection.came, 'goods_rec.t_collect', 'goods_rec.h_collect', Icons.arrow_downward_rounded);

  const RecordKind(this.wire, this.section, this.titleKey, this.hintKey, this.icon);

  /// The `kind` POST /api/sc/movements/trade takes (or an id for the other forms).
  final String wire;
  final RecordSection section;
  final String titleKey;
  final String hintKey;
  final IconData icon;

  /// Sell, buy, samples, move, collect: one form (POST /api/sc/movements/trade).
  bool get isTrade => this != send && this != gotBack && this != receiveFirst;

  /// Trade records whose lines come from my stock (the rest name a material).
  bool get fromStock => const {sell, returnToSupplier, sample, returnableSample, move, collect}.contains(this);

  bool get needsParty => this != move;

  /// Where goods land at one of my places (asked only when I have places).
  bool get asksToPlace => const {move, buy, buyerReturned, collect}.contains(this);

  /// Label above the party field.
  String get partyLabelKey => switch (this) {
        sell => 'goods_rec.to_buyer',
        returnToSupplier => 'goods_rec.to_supplier',
        buy => 'goods_rec.from_supplier',
        buyerReturned => 'goods_rec.from_buyer',
        collect => 'goods_rec.from_whom',
        receiveFirst => 'goods_rec.from_who',
        _ => 'goods_rec.to_whom',
      };
}
