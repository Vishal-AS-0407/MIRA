// Record → Send for work: to whom, which work, what goes (one or more materials), when it should come back, DC no.,
// the owner's rate and a note. POST /api/sc/movements/send; a 409 "less in stock" lets the owner record anyway with a
// reason. Mirrors web/src/screens/goods/SendForm.tsx (the size × colour grid and DC photo stay on the web app).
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

class GoodsSendScreen extends StatefulWidget {
  const GoodsSendScreen({super.key, required this.owner});

  /// Owner (may set rates and record stock never entered) or staff.
  final bool owner;
  @override
  State<GoodsSendScreen> createState() => _GoodsSendScreenState();
}

class _GoodsSendScreenState extends State<GoodsSendScreen> {
  Party? _party;
  List<Process> _procs = const [];
  Process? _proc;
  final _lines = [RecordLine()];
  String? _expected;
  final _dc = TextEditingController();
  final _rate = TextEditingController();
  final _note = TextEditingController();
  final _cid = newClientId();
  final _feedback = GlobalKey();
  ShortStock? _short;
  bool _busy = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        final r = asMap(await AppServices.of(context).api.get('/api/sc/templates'));
        if (mounted) setState(() => _procs = [for (final p in asMapList(r['processes'])) Process.fromJson(p)].where((p) => !p.inHouseOnly).toList());
      } catch (e) {
        if (mounted) setState(() => _error = e);
      }
    });
  }

  @override
  void dispose() {
    _dc.dispose();
    _rate.dispose();
    _note.dispose();
    super.dispose();
  }

  bool get _ready => _party != null && _proc != null && _lines.every((l) => l.ready);

  String? _rateBasis(BuildContext context) => switch (_proc?.rateBasis) {
        'per_input_mass' || 'per_output_piece' || 'per_good_output_piece' || 'lump_sum' => context.t('goods_rec.rate_b_${_proc!.rateBasis}'),
        _ => null,
      };

  Future<void> _save({String? untrackedReason}) async {
    final api = AppServices.of(context).api;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final body = sendBody(
        to: _party!,
        processKey: _proc!.key,
        lines: _lines,
        clientId: _cid,
        expectedAt: _expected,
        dc: _dc.text,
        note: _note.text,
        rate: _rate.text,
        owner: widget.owner,
        untrackedReason: untrackedReason,
      );
      final saved = SavedRecord.fromJson(await api.post('/api/sc/movements/send', body));
      if (mounted) Navigator.pop(context, saved);
    } catch (e) {
      if (!mounted) return;
      final short = shortStockFrom(e);
      setState(() => short != null ? _short = short : _error = e);
      revealAfterFrame(_feedback);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickSpec(int i) async {
    final r = await showSpecPicker(context, api: AppServices.of(context).api);
    if (r == null || !mounted) return;
    setState(() {
      _lines[i].spec = r;
      _lines[i].unit = pickableUnits(r.units).firstOrNull ?? '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final api = AppServices.of(context).api;
    return Scaffold(
      appBar: AppBar(title: Text(context.t('goods_rec.send'))),
      bottomNavigationBar: SaveBar(busy: _busy, onSave: _ready ? _save : null),
      // Built in full (not lazily) so a message at the end can be scrolled into view.
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          FieldLabel(context.t('goods_rec.to')),
          PickField(
            key: const ValueKey('send-party'),
            value: _party?.name,
            placeholder: context.t('goods_rec.pick_party'),
            trailing: context.t('goods_rec.change'),
            onTap: () async {
              final p = await showPartyPicker(context, api: api);
              if (p != null) setState(() => _party = p);
            },
          ),
          const SizedBox(height: 20),
          FieldLabel(context.t('goods_rec.work')),
          if (_procs.isEmpty && _error == null) const LinearProgressIndicator(),
          ChoiceRow<Process>(
            keyPrefix: 'work',
            id: (p) => p.key,
            options: _procs,
            selected: _proc,
            label: (p) => processName(context, p.key, p.labels),
            onSelected: (p) => setState(() => _proc = p),
          ),
          const SizedBox(height: 20),
          Text(context.t('goods_rec.what'), style: AppFonts.head(size: 17, weight: FontWeight.w600)),
          const SizedBox(height: 8),
          for (var i = 0; i < _lines.length; i++) ...[
            RecordLineCard(
              key: ObjectKey(_lines[i]),
              line: _lines[i],
              index: i,
              onPickSpec: () => _pickSpec(i),
              onChanged: () => setState(() => _short = null),
              onRemove: _lines.length > 1 ? () => setState(() => _lines.removeAt(i)) : null,
              theyLabel: context.t('goods_rec.they_got'),
              theyHint: context.t('goods_rec.they_got_hint'),
            ),
            const SizedBox(height: 10),
          ],
          Align(
            alignment: Alignment.centerLeft,
            child: PillButton(key: const ValueKey('send-add-line'), label: context.t('goods_rec.material'), icon: Icons.add_rounded, variant: PillVariant.ghost, onPressed: () => setState(() => _lines.add(RecordLine()))),
          ),
          const SizedBox(height: 16),
          FieldLabel(context.t('goods_rec.expected'), hint: _proc == null ? null : context.t('goods_rec.usual_days', {'n': _proc!.turnaroundDays})),
          DateField(key: const ValueKey('send-expected'), value: _expected, placeholder: '—', onPick: (d) => setState(() => _expected = d)),
          const SizedBox(height: 16),
          TextField(key: const ValueKey('send-dc'), controller: _dc, decoration: InputDecoration(labelText: context.t('goods_rec.dc'), hintText: '0412')),
          if (widget.owner) ...[
            const SizedBox(height: 16),
            FieldLabel(context.t('goods_rec.rate'), hint: context.t('goods_rec.rate_hint')),
            Row(children: [
              SizedBox(width: 150, child: NumberField(key: const ValueKey('send-rate'), controller: _rate, prefix: '₹ ')),
              if (_rateBasis(context) != null) ...[const SizedBox(width: 10), Expanded(child: Text(_rateBasis(context)!, style: AppFonts.body(size: 14, color: AppColors.meta)))],
            ]),
          ],
          const SizedBox(height: 16),
          TextField(key: const ValueKey('send-note'), controller: _note, decoration: InputDecoration(labelText: context.t('goods_rec.note'))),
          Column(key: _feedback, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (_short != null) ...[
              const SizedBox(height: 16),
              ShortStockBox(
                text: context.t('goods_rec.short_body', {'have': goodsQty(_short!.available, _short!.dim), 'need': goodsQty(_short!.needed, _short!.dim)}),
                owner: widget.owner,
                busy: _busy,
                onRecordAnyway: (reason) => _save(untrackedReason: reason),
              ),
            ],
            if (_error != null) ErrorLine(errorText(context, _error)),
          ]),
        ]),
      ),
    );
  }
}
