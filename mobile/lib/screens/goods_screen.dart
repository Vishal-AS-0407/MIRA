// Goods (supply chain): what is out with job workers, what is coming in (with records to check and confirm), and
// what is in my unit. Reads /api/sc/home and /api/sc/goods/{out,coming,in}; a "to confirm" record opens
// GoodsRecordScreen. The Record button opens the recording forms (goods_record_sheet.dart); after a save the tab
// offers Undo while the server allows it. Mirrors web/src/screens/goods/Goods.tsx.
import 'package:material_ui/material_ui.dart';

import '../api/json.dart';
import '../app_services.dart';
import '../goods/goods_format.dart';
import '../goods/record_body.dart';
import '../i18n/i18n.dart';
import '../theme/tokens.dart';
import '../widgets/ui.dart';
import 'goods_record_screen.dart';
import 'goods_record_sheet.dart';

enum GoodsTab { out, coming, inUnit }

class GoodsScreen extends StatefulWidget {
  const GoodsScreen({super.key});
  @override
  State<GoodsScreen> createState() => _GoodsScreenState();
}

class _GoodsScreenState extends State<GoodsScreen> {
  GoodsTab _tab = GoodsTab.out;
  Map<String, dynamic>? _chips;

  /// 'owner' or 'staff' in this business's Goods (GET /api/sc/home); staff can't set rates.
  String _role = 'owner';

  /// The tab's own messenger: its snackbars sit in this Scaffold, above the Record button (the shell's would cover it).
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  final _lists = <GoodsTab, Map<String, dynamic>>{};
  Object? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  static String _path(GoodsTab t) => switch (t) { GoodsTab.out => '/api/sc/goods/out', GoodsTab.coming => '/api/sc/goods/coming', GoodsTab.inUnit => '/api/sc/goods/in' };

  Future<void> _load() async {
    final api = AppServices.of(context).api;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await initGoodsDates();
      final results = await Future.wait([api.get('/api/sc/home'), api.get(_path(_tab))]);
      if (!mounted) return;
      setState(() {
        _chips = asMap(asMap(results[0])['chips']);
        _role = asStr(asMap(results[0])['role'], 'owner');
        _lists[_tab] = asMap(results[1]);
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _record() async {
    final kind = await showRecordSheet(context);
    if (kind == null || !mounted) return;
    final saved = await startRecord(context, kind: kind, owner: _role == 'owner');
    if (saved == null || !mounted) return;
    _lists.clear();
    _load();
    _offerUndo(saved);
  }

  /// "Saved. You can undo for 10 minutes." with Undo while the record's undo window is open.
  void _offerUndo(SavedRecord saved) {
    final messenger = _messenger.currentState!;
    final api = AppServices.of(context).api;
    final left = saved.undoUntil == null ? Duration.zero : Duration(milliseconds: saved.undoUntil! - DateTime.now().millisecondsSinceEpoch);
    final canUndo = left > const Duration(seconds: 2);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      key: const ValueKey('record-saved'),
      content: Text(context.t(canUndo ? 'goods_rec.saved' : 'goods_rec.saved_short')),
      duration: canUndo && left < const Duration(seconds: 12) ? left : const Duration(seconds: 12),
      behavior: SnackBarBehavior.floating,
      action: !canUndo
          ? null
          : SnackBarAction(
              key: const ValueKey('record-undo'),
              label: context.t('goods_rec.undo'),
              onPressed: () async {
                final undone = context.t('goods_rec.undone');
                try {
                  await api.post('/api/sc/movements/${Uri.encodeComponent(saved.movementId)}/undo');
                  messenger.showSnackBar(SnackBar(content: Text(undone), behavior: SnackBarBehavior.floating));
                  if (!mounted) return;
                  _lists.clear();
                  _load();
                } catch (e) {
                  if (mounted) messenger.showSnackBar(SnackBar(content: Text(errorText(context, e)), behavior: SnackBarBehavior.floating));
                }
              },
            ),
    ));
  }

  void _select(GoodsTab t) {
    setState(() => _tab = t);
    if (!_lists.containsKey(t)) _load();
  }

  @override
  Widget build(BuildContext context) {
    final data = _lists[_tab];
    return ScaffoldMessenger(
      key: _messenger,
      child: Scaffold(
        appBar: AppBar(title: Text(context.t('goods.title'))),
        floatingActionButton: FloatingActionButton.extended(
          key: const ValueKey('goods-record'),
          onPressed: _record,
          backgroundColor: AppColors.primary,
          foregroundColor: AppColors.white,
          icon: const Icon(Icons.add_rounded),
          label: Text(context.t('goods_rec.record'), style: AppFonts.body(size: 15.5, weight: FontWeight.w700, color: AppColors.white)),
        ),
        body: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            // Room at the end so the last card can scroll clear of the Record button.
            padding: EdgeInsets.fromLTRB(16, 4, 16, 96 + MediaQuery.paddingOf(context).bottom),
            children: [
              _chipsRow(context),
              const SizedBox(height: 12),
              // One line per tab; scrolls sideways if the labels are long (Tamil), never splits a word.
              SingleChildScrollView(
                key: const ValueKey('goods-tabs'),
                scrollDirection: Axis.horizontal,
                child: Row(children: [
                  for (final (tab, key) in const [(GoodsTab.out, 'goods.tab_out'), (GoodsTab.coming, 'goods.tab_coming'), (GoodsTab.inUnit, 'goods.tab_in')])
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        key: ValueKey('goods-tab:${tab.name}'),
                        label: Text(context.t(key), maxLines: 1),
                        selected: _tab == tab,
                        showCheckmark: false,
                        selectedColor: AppColors.primaryTint,
                        labelStyle: AppFonts.body(size: 14.5, weight: FontWeight.w600, color: _tab == tab ? AppColors.primary : AppColors.ink2),
                        materialTapTargetSize: MaterialTapTargetSize.padded,
                        shape: StadiumBorder(side: BorderSide(color: _tab == tab ? AppColors.primary : AppColors.line)),
                        onSelected: (_) => _select(tab),
                      ),
                    ),
                ]),
              ),
              const SizedBox(height: 14),
              if (_error != null && data == null)
                EmptyState(title: context.t('goods.error'), action: context.t('goods.retry'), onAction: _load, icon: Icons.cloud_off_rounded)
              else if (data == null)
                const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
              else
                ...switch (_tab) {
                  GoodsTab.out => _outList(context, data),
                  GoodsTab.coming => _comingList(context, data),
                  GoodsTab.inUnit => _inList(context, data),
                },
              if (_loading && data != null) const Padding(padding: EdgeInsets.all(12), child: LinearProgressIndicator()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chipsRow(BuildContext context) {
    final c = _chips;
    if (c == null) return const SizedBox.shrink();
    final items = <(String, Tone, IconData, GoodsTab)>[
      if (asInt(c['late']) > 0) (context.t('goods.chip_late', {'n': asInt(c['late'])}), Tone.danger, Icons.warning_amber_rounded, GoodsTab.coming),
      if (asInt(c['toConfirm']) > 0) (context.t('goods.chip_confirm', {'n': asInt(c['toConfirm'])}), Tone.accent, Icons.fact_check_outlined, GoodsTab.coming),
      if (asInt(c['disputes']) > 0) (context.t('goods.chip_dispute', {'n': asInt(c['disputes'])}), Tone.clay, Icons.balance_rounded, GoodsTab.coming),
    ];
    if (items.isEmpty) return const SizedBox.shrink();
    return Wrap(spacing: 8, runSpacing: 8, children: [
      for (final (label, tone, icon, tab) in items)
        InkWell(
          borderRadius: AppRadius.all(AppRadius.pill),
          onTap: () => _select(tab),
          // 44 px tap target around the pill.
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Align(widthFactor: 1, child: StatusPill(label: label, tone: tone, icon: icon)),
          ),
        ),
    ]);
  }

  List<Widget> _empty(BuildContext context, String title, String hint) => [EmptyState(title: context.t(title), sub: context.t(hint), icon: Icons.inventory_2_outlined)];

  // ── Out with others: one card per party, its open jobs inside ─────────────
  List<Widget> _outList(BuildContext context, Map<String, dynamic> data) {
    final rows = asMapList(data['rows']);
    if (rows.isEmpty) return _empty(context, 'goods.empty_out', 'goods.empty_out_hint');
    final lang = context.i18n.lang;
    return [
      for (final r in rows)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Surface(
            radius: AppRadius.lg,
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text(asStr(r['name']), style: AppFonts.body(size: 15.5, weight: FontWeight.w700))),
                GoodsLateStatus(late: asMap(r['status'])),
              ]),
              Text(context.t('goods.since', {'date': goodsDate(asStrOrNull(r['since']), lang)}), style: AppFonts.body(size: 13, color: AppColors.meta)),
              for (final j in asMapList(r['jobs']).take(4)) _JobLine(job: j),
              if (asMapList(r['jobs']).length > 4) Text('+${asMapList(r['jobs']).length - 4}', style: AppFonts.body(size: 13, color: AppColors.meta)),
            ]),
          ),
        ),
    ];
  }

  // ── Coming in: records to check first, then the jobs we're waiting for ────
  List<Widget> _comingList(BuildContext context, Map<String, dynamic> data) {
    final toConfirm = asMapList(data['toConfirm']);
    final rows = asMapList(data['rows']);
    if (rows.isEmpty && toConfirm.isEmpty) return _empty(context, 'goods.empty_coming', 'goods.empty_coming_hint');
    final lang = context.i18n.lang;
    return [
      if (toConfirm.isNotEmpty) ...[
        SectionTitle(context.t('goods.to_confirm')),
        const SizedBox(height: 8),
        for (final c in toConfirm)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Surface(
              key: ValueKey('confirm:${c['movementId']}'),
              radius: AppRadius.lg,
              padding: const EdgeInsets.all(14),
              onTap: () async {
                final changed = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => GoodsRecordScreen(movementId: asStr(c['movementId']))));
                if (changed == true) _load();
              },
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(asStr(c['name']), style: AppFonts.body(size: 15.5, weight: FontWeight.w700)),
                    const SizedBox(height: 4),
                    StatusPill(label: context.t('goods.badge_check'), tone: Tone.accent, icon: Icons.fact_check_outlined),
                    for (final l in asMapList(c['lines']))
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text.rich(TextSpan(children: [
                          TextSpan(text: '${goodsQty(asDouble(l['sent']), asStr(l['dim']))} ', style: AppFonts.body(size: 14.5, weight: FontWeight.w700)),
                          TextSpan(text: asStr(l['label']), style: AppFonts.body(size: 14.5)),
                        ])),
                      ),
                    Text(goodsDate(asStrOrNull(c['business_date']), lang), style: AppFonts.body(size: 13, color: AppColors.meta)),
                  ]),
                ),
                const Icon(Icons.chevron_right_rounded, color: AppColors.meta),
              ]),
            ),
          ),
        const SizedBox(height: 12),
      ],
      for (final j in rows)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Surface(
            radius: AppRadius.lg,
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text(asStr(j['name']), style: AppFonts.body(size: 15.5, weight: FontWeight.w700))),
                GoodsLateStatus(late: asMap(j['late'])),
              ]),
              _JobLine(job: j),
              if (asStrOrNull(j['expected_at']) != null)
                Text(context.t('goods.expected_on', {'date': goodsDate(asStrOrNull(j['expected_at']), lang)}), style: AppFonts.body(size: 13, color: AppColors.meta)),
            ]),
          ),
        ),
    ];
  }

  // ── In my unit: holdings ──────────────────────────────────────────────────
  List<Widget> _inList(BuildContext context, Map<String, dynamic> data) {
    final mine = asMapList(data['mine']);
    if (mine.isEmpty) return _empty(context, 'goods.empty_in', 'goods.empty_in_hint');
    return [
      for (final h in mine)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Surface(
            radius: AppRadius.lg,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(asStr(h['label']), style: AppFonts.body(size: 14.5, weight: FontWeight.w600)),
                  if (asStr(h['state']) != 'ok' && asStr(h['state']).isNotEmpty) ...[const SizedBox(height: 4), _StatePill(state: asStr(h['state']))],
                ]),
              ),
              const SizedBox(width: 8),
              Text(goodsQty(asDouble(h['qty']), asStr(h['dim'])), style: AppFonts.money(size: 16)),
            ]),
          ),
        ),
    ];
  }
}

/// "Cutting · Finished navy single jersey · 10 kg to come".
class _JobLine extends StatelessWidget {
  const _JobLine({required this.job});
  final Map<String, dynamic> job;
  @override
  Widget build(BuildContext context) {
    final process = asStr(job['process_key']);
    final processName = process.isEmpty ? '' : context.t('goods.p_$process');
    final label = asStrOrNull(job['outputLabel']) ?? asStr(job['inputLabel']);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: Text(
            [if (processName.isNotEmpty && processName != 'goods.p_$process') processName, label].where((x) => x.isNotEmpty).join(' · '),
            style: AppFonts.body(size: 14, color: AppColors.ink2),
          ),
        ),
        const SizedBox(width: 8),
        Text(goodsQty(asDouble(job['pending']), asStr(job['dim'])), style: AppFonts.body(size: 14, weight: FontWeight.w700)),
      ]),
    );
  }
}

/// Late / due today / on time: text + colour + icon.
class GoodsLateStatus extends StatelessWidget {
  const GoodsLateStatus({super.key, required this.late});
  final Map<String, dynamic> late;
  @override
  Widget build(BuildContext context) => switch (asStr(late['status'])) {
        'late' => StatusPill(label: context.t('goods.late', {'n': asInt(late['days'])}), tone: Tone.danger, icon: Icons.warning_amber_rounded),
        'due_today' => StatusPill(label: context.t('goods.due_today'), tone: Tone.accent, icon: Icons.schedule_rounded),
        'on_time' => StatusPill(label: context.t('goods.on_time'), tone: Tone.neutral, icon: Icons.check_circle_outline_rounded),
        _ => const SizedBox.shrink(),
      };
}

class _StatePill extends StatelessWidget {
  const _StatePill({required this.state});
  final String state;
  @override
  Widget build(BuildContext context) => switch (state) {
        'in_transit' => StatusPill(label: context.t('goods.st_in_transit'), tone: Tone.accent, icon: Icons.local_shipping_outlined),
        'disputed' => StatusPill(label: context.t('goods.st_disputed'), tone: Tone.clay, icon: Icons.balance_rounded),
        'held' => StatusPill(label: context.t('goods.st_held'), tone: Tone.neutral, icon: Icons.pause_circle_outline_rounded),
        _ => const SizedBox.shrink(),
      };
}
