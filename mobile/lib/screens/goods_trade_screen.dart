// Record → Sell · Return to supplier · Give / lend a sample · Move · Buy · Buyer returned · Collect (one form,
// POST /api/sc/movements/trade). Outgoing records pick from my stock, one holder at a time; incoming ones name the
// material. Mirrors web/src/screens/goods/TradeForm.tsx.
import 'package:material_ui/material_ui.dart';

import '../api/json.dart';
import '../app_services.dart';
import '../goods/goods_format.dart';
import '../goods/goods_models.dart';
import '../goods/record_body.dart';
import '../goods/record_kinds.dart';
import '../i18n/i18n.dart';
import '../theme/tokens.dart';
import '../widgets/goods_fields.dart';
import '../widgets/ui.dart';
import 'goods_pickers.dart';

/// Stock rows this kind of record may draw from: collect → my goods kept with that party; move → at my places;
/// the rest → my places or my goods kept with others.
List<StockRow> tradeChoices(RecordKind kind, List<StockRow> stock, Party? party) => stock
    .where((x) => x.spec != null)
    .where((x) => switch (kind) {
          RecordKind.collect => party != null && x.withParty?['id'] == party.id,
          RecordKind.move => x.withParty == null,
          _ => true,
        })
    .toList();

class GoodsTradeScreen extends StatefulWidget {
  const GoodsTradeScreen({super.key, required this.kind, required this.owner});
  final RecordKind kind;
  final bool owner;
  @override
  State<GoodsTradeScreen> createState() => _GoodsTradeScreenState();
}

class _GoodsTradeScreenState extends State<GoodsTradeScreen> {
  Party? _party;
  List<StockRow> _stock = const [];
  List<Map<String, dynamic>> _places = const [];
  late final List<RecordLine> _lines = widget.kind.fromStock ? [] : [RecordLine()];
  bool _inPlace = false;
  String? _toPlace;
  String? _until;
  final _dc = TextEditingController();
  final _rate = TextEditingController();
  String _cid = newClientId();
  final _feedback = GlobalKey();
  ShortStock? _short;
  bool _busy = false;
  Object? _error;
  String? _message;

  RecordKind get _kind => widget.kind;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final api = AppServices.of(context).api;
      try {
        final r = await Future.wait([api.get('/api/sc/stock'), api.get('/api/sc/places')]);
        if (!mounted) return;
        setState(() {
          _stock = [for (final s in asMapList(asMap(r[0])['rows'])) StockRow.fromJson(s)];
          _places = asMapList(asMap(r[1])['places']);
        });
      } catch (e) {
        if (mounted) setState(() => _error = e);
      }
    });
  }

  @override
  void dispose() {
    _dc.dispose();
    _rate.dispose();
    super.dispose();
  }

  StockRow? get _holder => _lines.map((l) => l.holding).whereType<StockRow>().firstOrNull;

  /// Ask where the goods land (move, buy, buyer returned, collect), only when I have places to choose from.
  bool get _showPlaces => _kind.asksToPlace && !_inPlace && _places.isNotEmpty;

  bool get _ready =>
      (!_kind.needsParty || _party != null) && _lines.isNotEmpty && _lines.every((l) => l.ready) && (_kind != RecordKind.move || _toPlace != null);

  Future<void> _save({String? untrackedReason}) async {
    final api = AppServices.of(context).api;
    setState(() {
      _busy = true;
      _error = null;
      _message = null;
    });
    try {
      final body = tradeBody(
        kind: _kind.wire,
        lines: _lines,
        clientId: _cid,
        party: _party,
        toPlaceId: _showPlaces ? _toPlace : null,
        inPlace: _inPlace,
        returnableUntil: _until,
        dc: _kind != RecordKind.move && !_inPlace ? _dc.text : '',
        rate: _rate.text,
        owner: widget.owner && (_kind == RecordKind.sell || _kind == RecordKind.buy),
        untrackedReason: untrackedReason,
      );
      final saved = SavedRecord.fromJson(await api.post('/api/sc/movements/trade', body));
      if (mounted) Navigator.pop(context, saved);
    } catch (e) {
      if (!mounted) return;
      final short = shortStockFrom(e);
      setState(() {
        if (short != null) {
          _short = short;
        } else if (errorCode(e) == 'they_record') {
          _message = context.t('goods_rec.they_record', {'name': _party?.name ?? ''});
        } else {
          _error = e;
        }
        // A refused save may be retried as a new record (as on the web).
        _cid = newClientId();
      });
      revealAfterFrame(_feedback);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickStock() async {
    final rows = tradeChoices(_kind, _stock, _party);
    final r = await showStockPicker(context, rows: rows, taken: {for (final l in _lines) if (l.holding != null) l.holding!.id});
    if (r == null || !mounted) return;
    if (_holder != null && _holder!.holderKey != r.holderKey) {
      setState(() => _message = context.t('goods_rec.one_holder'));
      revealAfterFrame(_feedback);
      return;
    }
    setState(() {
      _message = null;
      _lines.removeWhere((l) => l.spec == null && l.holding == null);
      _lines.add(RecordLine(holding: r, unit: pickableUnits(r.units).firstOrNull ?? ''));
    });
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
    final k = _kind;
    return Scaffold(
      appBar: AppBar(title: Text(context.t(k.titleKey))),
      bottomNavigationBar: SaveBar(busy: _busy, onSave: _ready ? _save : null),
      // Built in full (not lazily) so a message at the end can be scrolled into view.
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (k.needsParty) ...[
            FieldLabel(context.t(k.partyLabelKey)),
            PickField(
              key: const ValueKey('trade-party'),
              value: _party?.name,
              placeholder: context.t('goods_rec.pick_party'),
              trailing: context.t('goods_rec.change'),
              onTap: () async {
                final p = await showPartyPicker(context, api: api);
                if (p == null) return;
                setState(() {
                  _party = p;
                  if (k == RecordKind.collect) _lines.clear(); // collect draws from goods kept with this party only
                });
              },
            ),
            const SizedBox(height: 16),
          ],
          if (k == RecordKind.buy || k == RecordKind.sell)
            CheckboxListTile(
              key: const ValueKey('trade-in-place'),
              value: _inPlace,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(context.t(k == RecordKind.buy ? 'goods_rec.kept_at_seller' : 'goods_rec.kept_for_buyer'), style: AppFonts.body(size: 15, weight: FontWeight.w600)),
              onChanged: (v) => setState(() => _inPlace = v ?? false),
            ),
          Text(context.t('goods_rec.what'), style: AppFonts.head(size: 17, weight: FontWeight.w600)),
          const SizedBox(height: 8),
          for (var i = 0; i < _lines.length; i++) ...[
            RecordLineCard(
              key: ObjectKey(_lines[i]),
              line: _lines[i],
              index: i,
              onPickSpec: () => _pickSpec(i),
              onChanged: () => setState(() => _short = null),
              onRemove: () => setState(() => _lines.removeAt(i)),
              holdingTitle: _lines[i].holding == null ? null : [_lines[i].holding!.spec?.label ?? '', if (_lines[i].holding!.grade != 'A') context.t('goods_rec.g_${_lines[i].holding!.grade}')].join(' · '),
              holdingSub: _lines[i].holding == null
                  ? null
                  : [if (_lines[i].holding!.lot != null) _lines[i].holding!.lot!, stockWhere(context, _lines[i].holding!), context.t('goods_rec.have', {'qty': goodsQty(_lines[i].holding!.qty, _lines[i].holding!.dim)})].join(' · '),
              showGrade: true,
              theyLabel: k == RecordKind.buy && !_inPlace ? context.t('goods_rec.they_say') : null,
              theyHint: k == RecordKind.buy && !_inPlace ? context.t('goods_rec.they_say_hint') : null,
            ),
            const SizedBox(height: 10),
          ],
          Wrap(spacing: 8, runSpacing: 8, children: [
            if (k.fromStock) PillButton(key: const ValueKey('trade-pick-stock'), label: context.t('goods_rec.pick_stock'), icon: Icons.inventory_2_outlined, variant: PillVariant.ghost, onPressed: _pickStock),
            if (!k.fromStock) PillButton(key: const ValueKey('trade-add-line'), label: context.t('goods_rec.material'), icon: Icons.add_rounded, variant: PillVariant.ghost, onPressed: () => setState(() => _lines.add(RecordLine()))),
            // The owner may also sell material never entered as stock (recorded with a reason if it runs short).
            if (k.fromStock && k != RecordKind.collect && k != RecordKind.move && widget.owner)
              PillButton(
                key: const ValueKey('trade-other-material'),
                label: context.t('goods_rec.other_material'),
                icon: Icons.add_rounded,
                variant: PillVariant.ghost,
                onPressed: () {
                  setState(() => _lines.add(RecordLine()));
                  _pickSpec(_lines.length - 1);
                },
              ),
          ]),
          if (_showPlaces) ...[
            const SizedBox(height: 16),
            FieldLabel(context.t('goods_rec.to_place')),
            ChoiceRow<String>(
              keyPrefix: 'trade-place',
              options: [for (final p in _places) if (k != RecordKind.move || asStr(p['id']) != _holder?.placeId) asStr(p['id'])],
              selected: _toPlace,
              label: (id) => asStr(_places.firstWhere((p) => asStr(p['id']) == id)['name']),
              onSelected: (id) => setState(() => _toPlace = id),
            ),
          ],
          if (k == RecordKind.returnableSample) ...[
            const SizedBox(height: 16),
            FieldLabel(context.t('goods_rec.return_by')),
            DateField(key: const ValueKey('trade-until'), value: _until, placeholder: '—', onPick: (d) => setState(() => _until = d)),
          ],
          if (k != RecordKind.move && !_inPlace) ...[
            const SizedBox(height: 16),
            TextField(key: const ValueKey('trade-dc'), controller: _dc, decoration: InputDecoration(labelText: context.t('goods_rec.dc'))),
          ],
          if (widget.owner && (k == RecordKind.sell || k == RecordKind.buy)) ...[
            const SizedBox(height: 16),
            FieldLabel(context.t('goods_rec.rate'), hint: context.t('goods_rec.rate_hint')),
            Row(children: [
              SizedBox(width: 150, child: NumberField(key: const ValueKey('trade-rate'), controller: _rate, prefix: '₹ ')),
              const SizedBox(width: 10),
              Text(context.t('goods_rec.per', {'unit': _lines.firstOrNull?.unit.isNotEmpty == true ? _lines.first.unit : 'kg'}), style: AppFonts.body(size: 14, color: AppColors.meta)),
            ]),
          ],
          Column(key: _feedback, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (_short != null) ...[
              const SizedBox(height: 16),
              ShortStockBox(
                text: context.t('goods_rec.from_stock_short', {'have': goodsQty(_short!.available, _short!.dim), 'need': goodsQty(_short!.needed, _short!.dim)}),
                owner: widget.owner,
                busy: _busy,
                onRecordAnyway: (reason) => _save(untrackedReason: reason),
              ),
            ],
            if (_message != null) ErrorLine(_message!),
            if (_error != null) ErrorLine(errorText(context, _error)),
          ]),
        ]),
      ),
    );
  }
}
