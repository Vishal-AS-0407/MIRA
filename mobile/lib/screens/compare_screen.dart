// Side-by-side comparison of up to three suppliers from a results page (mirrors web/src/screens/Compare.tsx):
// price, total, stock, delivery, trust, rating, on-time, GST verified, manufacturer. The best value in each row is
// marked (lowest price / total / delivery, highest stock / trust / rating / on-time, "yes" for the badges).
import 'package:material_ui/material_ui.dart';

import '../api/json.dart';
import '../cards/card_payload.dart';
import '../cards/format.dart';
import '../i18n/i18n.dart';
import '../theme/tokens.dart';
import '../widgets/ui.dart';
import 'nav.dart';

enum Better { min, max, yes }

/// Which columns hold the best value of a row (none when every value is the same or fewer than two are known).
Set<int> bestColumns(List<Object?> values, Better better) {
  if (better == Better.yes) {
    final yes = {for (var i = 0; i < values.length; i++) if (values[i] == true) i};
    return yes.length == values.length ? const {} : yes;
  }
  final nums = [for (final v in values) v is num ? v : null];
  final known = nums.whereType<num>().toList();
  if (known.length < 2 || known.every((x) => x == known.first)) return const {};
  final target = better == Better.min ? known.reduce((a, b) => a < b ? a : b) : known.reduce((a, b) => a > b ? a : b);
  return {for (var i = 0; i < nums.length; i++) if (nums[i] == target) i};
}

class CompareScreen extends StatelessWidget {
  const CompareScreen({super.key, required this.cards, required this.unit, required this.qty, this.requirementId});

  /// The suppliers to compare (the screen shows the first three).
  final List<MatchCardData> cards;
  final String unit; // piece / kg / dozen
  final num? qty;
  final String? requirementId;

  @override
  Widget build(BuildContext context) {
    final shown = cards.take(3).toList();
    Map<String, dynamic> sup(MatchCardData c) => c.lines.first.supplier ?? const {};
    final per = context.t('unit.per_$unit');
    final rows = <(IconData, String, List<Object?>, List<String>, Better)>[
      (Icons.sell_outlined, context.t('results.row_price', {'unit': per}), [for (final c in shown) c.avgPrice], [for (final c in shown) inr(c.avgPrice)], Better.min),
      (
        Icons.account_balance_wallet_outlined,
        context.t('results.row_total', {'qty': qty == null ? '' : context.t('unit.qty_$unit', {'n': fmtNum(qty)})}),
        [for (final c in shown) c.total],
        [for (final c in shown) inr(c.total)],
        Better.min,
      ),
      (Icons.inventory_2_outlined, context.t('results.row_stock'), [for (final c in shown) c.lines.first.stock], [for (final c in shown) c.lines.first.stock == null ? '—' : fmtNum(c.lines.first.stock)], Better.max),
      (
        Icons.local_shipping_outlined,
        context.t('results.row_delivery'),
        [for (final c in shown) c.readyDays],
        [for (final c in shown) c.readyDays <= 1 ? context.t('results.ready_1') : context.t('results.ready_in', {'n': c.readyDays})],
        Better.min,
      ),
      (Icons.shield_outlined, context.t('results.row_trust'), [for (final c in shown) c.trust], [for (final c in shown) '${c.trust}'], Better.max),
      (
        Icons.star_outline_rounded,
        context.t('results.row_rating'),
        [for (final c in shown) asNumOrNull(sup(c)['ratingAvg'])],
        [for (final c in shown) asNumOrNull(sup(c)['ratingAvg'])?.toStringAsFixed(1) ?? '—'],
        Better.max,
      ),
      (
        Icons.schedule_rounded,
        context.t('results.row_ontime'),
        [for (final c in shown) asNumOrNull(sup(c)['onTimePct'])],
        [for (final c in shown) asNumOrNull(sup(c)['onTimePct']) == null ? '—' : '${asNumOrNull(sup(c)['onTimePct'])}%'],
        Better.max,
      ),
      (Icons.verified_outlined, context.t('results.row_gst'), [for (final c in shown) sup(c)['gstVerified'] == true], [for (final c in shown) context.t(sup(c)['gstVerified'] == true ? 'results.yes' : 'results.no')], Better.yes),
      (Icons.factory_outlined, context.t('results.row_mfr'), [for (final c in shown) sup(c)['isManufacturer'] == true], [for (final c in shown) context.t(sup(c)['isManufacturer'] == true ? 'results.yes' : 'results.no')], Better.yes),
    ];

    return Scaffold(
      appBar: AppBar(title: Text(context.t('results.compare_title'))),
      body: shown.length < 2
          ? EmptyState(title: context.t('results.only_one'), icon: Icons.compare_arrows_rounded)
          : SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(12, 8, 12, 24 + MediaQuery.paddingOf(context).bottom),
              child: Table(
                columnWidths: {0: const FlexColumnWidth(1.5), for (var i = 1; i <= shown.length; i++) i: const FlexColumnWidth()},
                defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                children: [
                  TableRow(children: [
                    const SizedBox.shrink(),
                    for (final c in shown)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 4, 4, 10),
                        child: Column(children: [
                          GarmentThumb(shape: c.shape, size: 40),
                          const SizedBox(height: 4),
                          Text(c.lines.first.businessName, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis, style: AppFonts.body(size: 13, weight: FontWeight.w700)),
                        ]),
                      ),
                  ]),
                  for (final (icon, label, values, shownValues, better) in rows)
                    _row(context, icon, label, shownValues, bestColumns(values, better)),
                  TableRow(children: [
                    const SizedBox.shrink(),
                    for (final c in shown)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
                        // Icon button: a text label wraps and clips in a third of a 360 dp screen (Tamil).
                        child: Center(
                          child: IconButton.filled(
                            key: ValueKey('compare-chat:${c.lines.first.businessId}'),
                            tooltip: '${context.t('storefront.open_chat')} · ${c.lines.first.businessName}',
                            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                            style: IconButton.styleFrom(backgroundColor: AppColors.primary, foregroundColor: AppColors.white),
                            onPressed: () => openDealWith(context, c.lines.first.businessId, requirementId: requirementId, listingId: c.lines.first.listingId),
                            icon: const Icon(Icons.chat_bubble_rounded),
                          ),
                        ),
                      ),
                  ]),
                ],
              ),
            ),
    );
  }

  TableRow _row(BuildContext context, IconData icon, String label, List<String> values, Set<int> best) => TableRow(
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: AppColors.line))),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(children: [
              Icon(icon, size: 16, color: AppColors.meta),
              const SizedBox(width: 6),
              // Whole words only (Tamil labels are long): shrink rather than split a word.
              Expanded(child: FitText(label, style: AppFonts.body(size: 13, color: AppColors.ink2), maxLines: 3, minSize: 9)),
            ]),
          ),
          for (var i = 0; i < values.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
              // The tick sits above the value so numbers like ₹46,000 get the whole column width.
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (best.contains(i)) const Padding(padding: EdgeInsets.only(bottom: 2), child: Icon(Icons.check_circle_rounded, size: 14, color: AppColors.success)),
                SizedBox(
                  width: double.infinity,
                  child: FitText(
                    values[i],
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    style: AppFonts.body(size: 13.5, weight: best.contains(i) ? FontWeight.w700 : FontWeight.w500, color: best.contains(i) ? AppColors.success : AppColors.ink),
                  ),
                ),
              ]),
            ),
        ],
      );
}
