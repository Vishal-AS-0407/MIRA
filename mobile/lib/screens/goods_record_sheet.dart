// The Goods tab's Record button: "What happened?" (goods went out / came in), then the matching form.
// Every form returns a SavedRecord when it saves, so the Goods tab can offer Undo.
import 'package:material_ui/material_ui.dart';

import '../api/json.dart';
import '../app_services.dart';
import '../goods/record_body.dart';
import '../goods/record_kinds.dart';
import '../i18n/i18n.dart';
import '../theme/tokens.dart';
import '../widgets/cards/deal_cards.dart' show SheetBody;
import '../widgets/ui.dart';
import 'goods_got_back_screen.dart';
import 'goods_pickers.dart';
import 'goods_receive_first_screen.dart';
import 'goods_send_screen.dart';
import 'goods_trade_screen.dart';

Future<RecordKind?> showRecordSheet(BuildContext context) => showModalBottomSheet<RecordKind>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (context) => SheetBody(title: context.t('goods_rec.what_happened'), children: [
        for (final (section, titleKey) in const [(RecordSection.out, 'goods_rec.went_out'), (RecordSection.came, 'goods_rec.came_in')]) ...[
          Text(context.t(titleKey), style: AppFonts.body(size: 13, weight: FontWeight.w600, color: AppColors.ink2)),
          const SizedBox(height: 8),
          for (final k in RecordKind.values.where((k) => k.section == section)) ...[
            _KindTile(kind: k),
            const SizedBox(height: 8),
          ],
          const SizedBox(height: 8),
        ],
      ]),
    );

class _KindTile extends StatelessWidget {
  const _KindTile({required this.kind});
  final RecordKind kind;
  @override
  Widget build(BuildContext context) => Surface(
        key: ValueKey('record-kind:${kind.wire}'),
        radius: AppRadius.lg,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        onTap: () => Navigator.pop(context, kind),
        child: Row(children: [
          Icon(kind.icon, size: 22, color: AppColors.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(context.t(kind.titleKey), style: AppFonts.body(size: 15.5, weight: FontWeight.w600)),
              Text(context.t(kind.hintKey), style: AppFonts.body(size: 12.5, color: AppColors.meta)),
            ]),
          ),
          const Icon(Icons.chevron_right_rounded, color: AppColors.meta),
        ]),
      );
}

/// Opens the form for [kind] (Got back first asks which job came back). Null when nothing was saved.
Future<SavedRecord?> startRecord(BuildContext context, {required RecordKind kind, required bool owner}) async {
  final nav = Navigator.of(context);
  Future<SavedRecord?> push(Widget screen) => nav.push<SavedRecord>(MaterialPageRoute(builder: (_) => screen));
  switch (kind) {
    case RecordKind.send:
      return push(GoodsSendScreen(owner: owner));
    case RecordKind.receiveFirst:
      return push(const GoodsReceiveFirstScreen());
    case RecordKind.gotBack:
      final api = AppServices.of(context).api;
      final List<Map<String, dynamic>> jobs;
      try {
        jobs = asMapList(asMap(await api.get('/api/sc/goods/coming'))['rows']);
      } catch (e) {
        if (context.mounted) showToast(context, errorText(context, e));
        return null;
      }
      if (!context.mounted) return null;
      final jobId = await showJobPicker(context, jobs: jobs);
      if (jobId == null) return null;
      return push(GoodsGotBackScreen(jobId: jobId, owner: owner));
    default:
      return push(GoodsTradeScreen(kind: kind, owner: owner));
  }
}
