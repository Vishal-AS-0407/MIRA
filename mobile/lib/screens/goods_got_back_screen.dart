// Record → Got back from work, against one open job: what was sent and what is back so far, what came back now
// (material, quantity, grade, rolls, their figure, "came back without work"), a balance line, and whether more is
// coming. POST /api/sc/jobs/:id/return. Mirrors web/src/screens/goods/GotBackForm.tsx.
import 'package:material_ui/material_ui.dart';

import '../api/json.dart';
import '../app_services.dart';
import '../goods/goods_format.dart';
import '../goods/goods_models.dart';
import '../goods/record_body.dart';
import '../i18n/i18n.dart';
import '../theme/tokens.dart';
import '../widgets/goods_fields.dart';
import '../widgets/ui.dart';
import 'goods_pickers.dart';

class GoodsGotBackScreen extends StatefulWidget {
  const GoodsGotBackScreen({super.key, required this.jobId, required this.owner});
  final String jobId;
  final bool owner;
  @override
  State<GoodsGotBackScreen> createState() => _GoodsGotBackScreenState();
}

class _GoodsGotBackScreenState extends State<GoodsGotBackScreen> {
  Map<String, dynamic>? _data;
  final _line = RecordLine();
  final _qty = TextEditingController();
  final _rolls = TextEditingController();
  final _they = TextEditingController();
  final _rate = TextEditingController();
  bool _unprocessed = false;
  bool? _last;
  final _cid = newClientId();
  final _feedback = GlobalKey();
  bool _busy = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _qty.dispose();
    _rolls.dispose();
    _they.dispose();
    _rate.dispose();
    super.dispose();
  }

  /// The job, then a default material: this job's last output, else what was sent (as on the web).
  Future<void> _load() async {
    final api = AppServices.of(context).api;
    try {
      final d = asMap(await api.get('/api/sc/jobs/${Uri.encodeComponent(widget.jobId)}'));
      if (mounted) setState(() => _data = d);
      final specId = asStrOrNull(d['lastOutputSpecId']) ?? asStrOrNull(d['inputSpecId']);
      if (specId == null) return;
      final recent = [for (final s in asMapList(asMap(await api.get('/api/sc/specs'))['recent'])) Spec.fromJson(s)];
      final found = recent.where((s) => s.id == specId).firstOrNull;
      if (found == null || _line.spec != null) return;
      final r = await resolveSpec(api, found);
      if (mounted) _setSpec(r);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  void _setSpec(ResolvedSpec r) => setState(() {
        _line.spec = r;
        _line.unit = pickableUnits(r.units).firstOrNull ?? '';
      });

  Map<String, dynamic> get _job => asMap(_data?['job']);

  int? get _entered => _line.spec == null ? null : (parseQty(_line.qty) == null ? null : toBase(parseQty(_line.qty)!, _line.unit, _line.spec!.dim));
  int? get _declared => _line.spec == null ? null : (parseQty(_they.text) == null ? null : toBase(parseQty(_they.text)!, _line.unit, _line.spec!.dim));

  /// Balance after this return, in the job's own dimension (kg in, pieces back has no common unit).
  ({double outputs, int pending, bool complete})? get _strip {
    final j = _job;
    if (j.isEmpty || _line.spec?.dim != asStr(j['dim'])) return null;
    final thisOut = _unprocessed ? 0 : (_declared ?? _entered ?? 0);
    final outputs = asDouble(j['outputs']) + thisOut;
    final p = approxPending(issued: asDouble(j['issued']), outputs: outputs, lossNormPct: asDouble(j['lossNormPct']), dim: asStr(j['dim']));
    return (outputs: outputs, pending: p.pending, complete: p.complete);
  }

  bool get _rateShown => widget.owner && _data?['rate_applies'] == true && _line.spec?.dim == 'count' && !_unprocessed;

  Future<void> _save() async {
    final api = AppServices.of(context).api;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final body = gotBackBody(line: _line, clientId: _cid, last: _last == true, rolls: _rolls.text, unprocessed: _unprocessed, rate: _rateShown ? ratePaise(_rate.text) : null);
      final saved = SavedRecord.fromJson(await api.post('/api/sc/jobs/${Uri.encodeComponent(widget.jobId)}/return', body));
      if (mounted) Navigator.pop(context, saved);
    } catch (e) {
      if (mounted) setState(() => _error = e);
      revealAfterFrame(_feedback);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _data;
    final lang = context.i18n.lang;
    return Scaffold(
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(context.t('goods_rec.got_back')),
          if (d != null) Text(asStr(d['performerName']), style: AppFonts.body(size: 13, color: AppColors.meta), maxLines: 1, overflow: TextOverflow.ellipsis),
        ]),
      ),
      bottomNavigationBar: d == null ? null : SaveBar(busy: _busy, onSave: _line.spec != null && (_entered ?? 0) > 0 && _last != null ? _save : null),
      body: d == null
          ? (_error != null ? EmptyState(title: errorText(context, _error), action: context.t('goods.retry'), onAction: _load, icon: Icons.cloud_off_rounded) : const Center(child: CircularProgressIndicator()))
          : SingleChildScrollView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _summary(context, d, lang),
              const SizedBox(height: 20),
              Text(context.t('goods_rec.came_back'), style: AppFonts.head(size: 17, weight: FontWeight.w600)),
              const SizedBox(height: 8),
              PickField(
                key: const ValueKey('back-material'),
                value: _line.spec?.spec.label,
                placeholder: '${context.t('goods_rec.material')} · ${context.t('goods_rec.pick')}',
                trailing: context.t('goods_rec.change'),
                onTap: () async {
                  final r = await showSpecPicker(context, api: AppServices.of(context).api);
                  if (r != null) _setSpec(r);
                },
              ),
              if (_line.spec != null) ..._fields(context),
              ..._balance(context),
              Column(key: _feedback, crossAxisAlignment: CrossAxisAlignment.stretch, children: [if (_error != null) ErrorLine(errorText(context, _error))]),
            ])),
    );
  }

  Widget _summary(BuildContext context, Map<String, dynamic> d, String lang) {
    final j = _job;
    final dim = asStr(j['dim'], 'mass');
    final process = asMap(d['process']);
    Widget row(String label, String value, [String? sub]) => Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: Text(label, style: AppFonts.body(size: 14, color: AppColors.meta))),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text(value, style: AppFonts.body(size: 14, weight: FontWeight.w700)),
              if (sub != null) Text(sub, style: AppFonts.body(size: 12, color: AppColors.meta)),
            ]),
          ]),
        );
    return Surface(
      radius: AppRadius.lg,
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(
          [processName(context, asStr(j['process_key']), {for (final e in process.entries) e.key: '${e.value}'}), asStr(j['inputLabel'])].where((s) => s.isNotEmpty).join(' · '),
          style: AppFonts.head(size: 16, weight: FontWeight.w600),
        ),
        row('${context.t('goods_rec.sent')} · ${goodsDate(asStrOrNull(j['since']), lang)}', goodsQty(asDouble(j['sent']), dim)),
        row(context.t('goods_rec.received_by', {'name': asStr(d['performerName'])}), goodsQty(asDouble(j['issued']), dim), asStr(j['issuedBasis']) == 'sent' ? context.t('goods_rec.based_on_sent') : null),
        row(context.t('goods_rec.back_so_far'), goodsQty(asDouble(j['outputs']), dim)),
      ]),
    );
  }

  List<Widget> _fields(BuildContext context) => [
        const SizedBox(height: 12),
        QtyUnitRow(
          keyPrefix: 'back',
          qty: _qty,
          units: _line.units,
          unit: _line.unit,
          onQty: (v) => setState(() {
            _line.qty = v;
            // As on the web: a part return defaults to "more coming"; one that looks complete must be answered.
            final s = _strip;
            if (s != null && (_entered ?? 0) > 0) {
              if (_last == null && !s.complete) _last = false;
              if (s.complete && _last == false) _last = null;
            }
          }),
          onUnit: (u) => setState(() => _line.unit = u),
        ),
        const SizedBox(height: 14),
        FieldLabel(context.t('goods_rec.grade')),
        GradeRow(keyPrefix: 'back-grade', grade: _line.grade, onGrade: (g) => setState(() => _line.grade = g)),
        const SizedBox(height: 14),
        Align(alignment: AlignmentDirectional.centerStart, child: SizedBox(width: 180, child: NumberField(key: const ValueKey('back-rolls'), controller: _rolls, integer: true, label: context.t('goods_rec.rolls')))),
        const SizedBox(height: 14),
        NumberField(
          key: const ValueKey('back-they'),
          controller: _they,
          label: context.t('goods_rec.they_sent'),
          onChanged: (v) => setState(() => _line.theyFigure = v),
        ),
        Padding(padding: const EdgeInsets.only(top: 4), child: Text(context.t('goods_rec.they_sent_hint'), style: AppFonts.body(size: 12.5, color: AppColors.meta))),
        const SizedBox(height: 8),
        CheckboxListTile(
          key: const ValueKey('back-unprocessed'),
          value: _unprocessed,
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(context.t('goods_rec.unprocessed'), style: AppFonts.body(size: 14.5, color: AppColors.ink2)),
          onChanged: (v) => setState(() => _unprocessed = v ?? false),
        ),
        if (_rateShown) ...[
          const SizedBox(height: 8),
          FieldLabel(context.t('goods_rec.rate'), hint: context.t('goods_rec.rate_hint')),
          Align(alignment: AlignmentDirectional.centerStart, child: SizedBox(width: 150, child: NumberField(key: const ValueKey('back-rate'), controller: _rate, prefix: '₹ '))),
        ],
      ];

  List<Widget> _balance(BuildContext context) {
    final s = _strip;
    if ((_entered ?? 0) <= 0) return const [];
    final j = _job;
    final dim = asStr(j['dim'], 'mass');
    final complete = s?.complete ?? false;
    return [
      if (s != null) ...[
        const SizedBox(height: 16),
        Container(
          key: const ValueKey('back-balance'),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: AppColors.sunken, borderRadius: BorderRadius.circular(16)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${goodsQty(asDouble(j['issued']), dim)} → ${context.t('goods_rec.back_so_far').toLowerCase()} ${goodsQty(s.outputs, dim)}', style: AppFonts.body(size: 14.5, color: AppColors.ink2)),
            if (s.pending > 0)
              Text(
                '${context.t('goods_rec.approx')} ${goodsQty(s.pending, dim)} ${context.t('goods_rec.still_there')} (${context.t('goods_rec.est_note', {'pct': fmtPct(asDouble(j['lossNormPct']))})})',
                style: AppFonts.body(size: 14.5, color: AppColors.ink2),
              ),
          ]),
        ),
      ],
      const SizedBox(height: 16),
      Text(complete ? context.t('goods_rec.looks_complete') : context.t('goods_rec.is_last'), style: AppFonts.body(size: 15, weight: FontWeight.w600)),
      const SizedBox(height: 8),
      ChoiceRow<bool>(keyPrefix: 'back-last', options: const [true, false], selected: _last, label: (v) => context.t(v ? 'goods_rec.last' : 'goods_rec.more'), onSelected: (v) => setState(() => _last = v)),
    ];
  }
}

/// "2" / "2.5" for a percentage.
String fmtPct(double v) => v == v.roundToDouble() ? '${v.round()}' : '$v';
