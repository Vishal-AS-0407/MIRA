// One Goods record (GET /api/sc/movements/:id): who sent what to whom, both sides' figures per line, and — when
// it's mine to check — a figure per line (pre-filled with the sent figure) and Confirm.
// Who checks: the job worker gives its own figure on a return the owner recorded (POST …/sender-figure);
// otherwise the receiver confirms what arrived (POST …/confirm). Mirrors web/src/screens/goods/MovementScreen.tsx.
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api/json.dart';
import '../app_services.dart';
import '../goods/goods_format.dart';
import '../i18n/i18n.dart';
import '../theme/tokens.dart';
import '../widgets/ui.dart';

/// Which endpoint (if any) my business uses to check this record; null when there is nothing for me to check.
String? recordCheckEndpoint(Map<String, dynamic> m, String myBusinessId) {
  final from = asMap(m['from']);
  final to = asMap(m['to']);
  final iAmSender = asStr(from['k']) == 'b' && asStr(from['id']) == myBusinessId;
  final iAmReceiver = asStr(to['k']) == 'b' && asStr(to['id']) == myBusinessId;
  if (m['cancelled'] == true || asStr(m['recorder']) == myBusinessId) return null;
  if (asStr(m['action']) == 'return_from_work' && iAmSender) return 'sender-figure';
  return iAmReceiver ? 'confirm' : null;
}

/// Display unit for a dimension (what the confirm endpoints take with a figure).
String unitFor(String dim) => switch (dim) { 'mass' => 'kg', 'length' => 'm', _ => 'pcs' };

class GoodsRecordScreen extends StatefulWidget {
  const GoodsRecordScreen({super.key, required this.movementId});
  final String movementId;
  @override
  State<GoodsRecordScreen> createState() => _GoodsRecordScreenState();
}

class _GoodsRecordScreenState extends State<GoodsRecordScreen> {
  Map<String, dynamic>? _m;
  Object? _error;
  final _fields = <String, TextEditingController>{};
  bool _busy = false;
  bool _changed = false;
  String? _saved;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final m = asMap(await AppServices.of(context).api.get('/api/sc/movements/${Uri.encodeComponent(widget.movementId)}'));
      for (final l in asMapList(m['lines'])) {
        final sent = asMapList(l['sent']);
        _fields.putIfAbsent(asStr(l['line_id']), () => TextEditingController(text: sent.isEmpty ? '' : _plain(asDouble(sent.last['qty']))));
      }
      if (mounted) setState(() => _m = m);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  static String _plain(double v) => v == v.roundToDouble() ? '${v.round()}' : '$v';

  List<Map<String, dynamic>> _pending(Map<String, dynamic> m, String endpoint, String me) => asMapList(m['lines'])
      .where((l) => !asMapList(endpoint == 'sender-figure' ? l['sent'] : l['received']).any((a) => asStr(a['by']) == me))
      .toList();

  Future<void> _submit(Map<String, dynamic> m, String endpoint, List<Map<String, dynamic>> pending) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await AppServices.of(context).api.post('/api/sc/movements/${Uri.encodeComponent(asStr(m['id']))}/$endpoint', {
        'lines': [
          for (final l in pending)
            {'line_id': asStr(l['line_id']), 'qty': double.tryParse(_fields[asStr(l['line_id'])]!.text) ?? 0, 'unit': unitFor(asStr(l['dim']))},
        ],
      });
      _changed = true;
      if (!mounted) return;
      setState(() => _saved = context.t('goods.confirmed'));
      await _load();
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = _m;
    final me = AppServices.of(context).session.user?.businessId ?? '';
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_changed);
      },
      child: Scaffold(
        appBar: AppBar(title: Text(context.t('goods.record'))),
        body: m == null
            ? (_error != null ? EmptyState(title: errorText(context, _error), action: context.t('goods.retry'), onAction: _load, icon: Icons.cloud_off_rounded) : const Center(child: CircularProgressIndicator()))
            : _body(context, m, me),
      ),
    );
  }

  Widget _body(BuildContext context, Map<String, dynamic> m, String me) {
    final endpoint = recordCheckEndpoint(m, me);
    final pending = endpoint == null ? const <Map<String, dynamic>>[] : _pending(m, endpoint, me);
    final checking = pending.isNotEmpty;
    final lang = context.i18n.lang;
    final fromName = asStr(asMap(m['from'])['name']);
    final toName = asStr(asMap(m['to'])['name']);
    return ListView(
      padding: EdgeInsets.fromLTRB(16, 8, 16, 24 + MediaQuery.paddingOf(context).bottom),
      children: [
        if (checking) Text(context.t('goods.check_title'), style: AppFonts.head(size: 20, weight: FontWeight.w700)),
        Text('$fromName → $toName · ${goodsDate(asStrOrNull(m['business_date']), lang)}', style: AppFonts.body(size: 14, color: AppColors.ink2)),
        if (m['cancelled'] == true) ...[const SizedBox(height: 8), Text(context.t('goods.cancelled_note'), style: AppFonts.body(color: AppColors.meta))],
        if (checking) ...[const SizedBox(height: 8), Text(context.t('goods.check_hint'), style: AppFonts.body(size: 14, color: AppColors.ink2))],
        const SizedBox(height: 14),
        for (final l in asMapList(m['lines'])) _line(context, l, fromName, toName, editable: pending.any((p) => p['line_id'] == l['line_id'])),
        if (checking) ...[
          Text(context.t('goods.counted_exact'), style: AppFonts.body(size: 12.5, color: AppColors.meta)),
          if (_error != null) ErrorLine(errorText(context, _error)),
          const SizedBox(height: 14),
          PillButton(
            key: const ValueKey('record-confirm'),
            label: context.t('goods.confirm'),
            large: true,
            expand: true,
            loading: _busy,
            onPressed: pending.any((l) => (double.tryParse(_fields[asStr(l['line_id'])]!.text) ?? 0) <= 0) ? null : () => _submit(m, endpoint!, pending),
          ),
        ],
        if (_saved != null) Padding(padding: const EdgeInsets.only(top: 12), child: StatusPill(label: _saved!, tone: Tone.success, icon: Icons.check_circle_rounded)),
      ],
    );
  }

  Widget _line(BuildContext context, Map<String, dynamic> l, String fromName, String toName, {required bool editable}) {
    final dim = asStr(l['dim']);
    String latest(Object? list) {
      final a = asMapList(list);
      return a.isEmpty ? '—' : '${_plain(asDouble(a.last['qty']))} ${asStr(l['unit'], unitFor(dim))}';
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Surface(
        radius: AppRadius.lg,
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(asStr(l['label']), style: AppFonts.body(size: 15, weight: FontWeight.w600)),
          const SizedBox(height: 6),
          _figure(context, '${context.t('goods.sent')} ($fromName)', latest(l['sent'])),
          _figure(context, '${context.t('goods.received')} ($toName)', latest(l['received'])),
          if (editable) ...[
            const SizedBox(height: 8),
            TextField(
              key: ValueKey('figure:${l['line_id']}'),
              controller: _fields[asStr(l['line_id'])],
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[\d.]'))],
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(labelText: context.t('goods.received'), suffixText: unitFor(dim)),
            ),
          ],
        ]),
      ),
    );
  }

  Widget _figure(BuildContext context, String label, String value) => Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Row(children: [
          Expanded(child: Text(label, style: AppFonts.body(size: 13.5, color: AppColors.meta))),
          Text(value, style: AppFonts.body(size: 14, weight: FontWeight.w700)),
        ]),
      );
}
