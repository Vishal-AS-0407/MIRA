// Bottom sheets the recording forms open: who (my contacts and businesses I trade with, or a new contact), which
// material (my names, recent, or a new one built from its attributes), a row of my stock, and an open job.
// Mirror web/src/screens/goods/PartyPicker.tsx, SpecPicker.tsx and the stock / job sheets in TradeForm / Goods.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../api/json.dart';
import '../goods/goods_format.dart';
import '../goods/goods_models.dart';
import '../i18n/i18n.dart';
import '../theme/tokens.dart';
import '../widgets/cards/deal_cards.dart' show SheetBody;
import '../widgets/goods_fields.dart';
import '../widgets/ui.dart';

Future<T?> _sheet<T>(BuildContext context, Widget child) =>
    showModalBottomSheet<T>(context: context, isScrollControlled: true, showDragHandle: true, useSafeArea: true, builder: (_) => child);

/// A tappable list row: title, grey sub line, optional trailing text.
class _Row extends StatelessWidget {
  const _Row({super.key, required this.title, this.sub, this.trailing, required this.onTap});
  final String title;
  final String? sub;
  final String? trailing;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text(title, style: AppFonts.body(size: 15, weight: FontWeight.w600)),
                  if (sub != null && sub!.isNotEmpty) Text(sub!, style: AppFonts.body(size: 12.5, color: AppColors.meta)),
                ]),
              ),
              if (trailing != null) ...[const SizedBox(width: 8), Text(trailing!, style: AppFonts.body(size: 15, weight: FontWeight.w700))],
              if (trailing == null) const Icon(Icons.chevron_right_rounded, color: AppColors.meta),
            ]),
          ),
        ),
      );
}

Widget _listBox(List<Widget> rows) => DecoratedBox(
      decoration: BoxDecoration(border: Border.all(color: AppColors.line), borderRadius: BorderRadius.circular(18)),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: Column(children: [
          for (var i = 0; i < rows.length; i++) ...[if (i > 0) const Divider(height: 1, color: AppColors.line), rows[i]],
        ]),
      ),
    );

Widget _searchField({required String hint, required ValueChanged<String> onChanged, Key? key}) => TextField(
      key: key,
      onChanged: onChanged,
      decoration: InputDecoration(hintText: hint, prefixIcon: const Icon(Icons.search_rounded)),
    );

// ── Party ───────────────────────────────────────────────────────────────────

Future<Party?> showPartyPicker(BuildContext context, {required ApiClient api, bool businessOnly = false}) =>
    _sheet<Party>(context, _PartyPicker(api: api, businessOnly: businessOnly));

class _PartyPicker extends StatefulWidget {
  const _PartyPicker({required this.api, required this.businessOnly});
  final ApiClient api;
  final bool businessOnly;
  @override
  State<_PartyPicker> createState() => _PartyPickerState();
}

class _PartyPickerState extends State<_PartyPicker> {
  List<Party>? _list;
  Timer? _debounce;
  bool _adding = false;
  bool _busy = false;
  Object? _error;
  final _name = TextEditingController();
  final _phone = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load('');
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _name.dispose();
    _phone.dispose();
    super.dispose();
  }

  void _load(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 200), () async {
      try {
        final r = asMap(await widget.api.get('/api/sc/parties?q=${Uri.encodeQueryComponent(q)}'));
        if (mounted) setState(() => _list = [for (final p in asMapList(r['parties'])) Party.fromJson(p)]);
      } catch (_) {
        if (mounted) setState(() => _list = const []);
      }
    });
  }

  Future<void> _addContact() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = asMap(await widget.api.post('/api/sc/contacts', {'name': _name.text.trim(), if (_phone.text.trim().isNotEmpty) 'phone': _phone.text.trim()}));
      final c = asMap(r['contact']);
      if (mounted) Navigator.pop(context, Party(k: 'c', id: asStr(c['id']), name: asStr(c['name']), sub: asStrOrNull(c['role_hint'])));
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_adding) {
      return SheetBody(title: context.t('goods_rec.new_contact'), children: [
        TextField(key: const ValueKey('contact-name'), controller: _name, autofocus: true, onChanged: (_) => setState(() {}), decoration: InputDecoration(labelText: context.t('goods_rec.name'), hintText: context.t('goods_rec.name_ph'))),
        const SizedBox(height: 12),
        TextField(controller: _phone, keyboardType: TextInputType.phone, decoration: InputDecoration(labelText: context.t('goods_rec.phone'), helperText: context.t('goods_rec.phone_hint'), helperMaxLines: 2)),
        if (_error != null) ErrorLine(errorText(context, _error)),
        const SizedBox(height: 16),
        PillButton(key: const ValueKey('contact-save'), label: context.t('goods_rec.save'), large: true, expand: true, loading: _busy, onPressed: _name.text.trim().length < 2 ? null : _addContact),
      ]);
    }
    final list = (_list ?? const <Party>[]).where((p) => !widget.businessOnly || p.k == 'b').toList();
    return SheetBody(title: context.t('goods_rec.pick_party'), children: [
      _searchField(key: const ValueKey('party-search'), hint: context.t('goods_rec.search_people'), onChanged: _load),
      const SizedBox(height: 12),
      if (_list == null)
        const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()))
      else if (list.isNotEmpty)
        _listBox(
          [
            for (final p in list)
              _Row(
                key: ValueKey('party:${p.id}'),
                title: p.name,
                sub: [p.k == 'b' ? context.t('goods_rec.on_mira') : context.t('goods_rec.your_contact'), if (p.sub != null) p.sub!].join(' · '),
                onTap: () => Navigator.pop(context, p),
              ),
          ],
        ),
      if (!widget.businessOnly) ...[
        const SizedBox(height: 12),
        PillButton(key: const ValueKey('party-add'), label: context.t('goods_rec.new_contact'), icon: Icons.add_rounded, variant: PillVariant.secondary, expand: true, onPressed: () => setState(() => _adding = true)),
      ],
    ]);
  }
}

// ── Material ────────────────────────────────────────────────────────────────

Future<ResolvedSpec?> showSpecPicker(BuildContext context, {required ApiClient api}) => _sheet<ResolvedSpec>(context, _SpecPicker(api: api));

/// Resolves a spec the server already knows (to learn its units).
Future<ResolvedSpec> resolveSpec(ApiClient api, Spec s) async =>
    ResolvedSpec.fromJson(asMap(await api.post('/api/sc/specs/resolve', {'material_type_id': s.materialTypeId, 'attrs': s.attrs})));

enum _SpecStep { list, kind, attrs }

class _SpecPicker extends StatefulWidget {
  const _SpecPicker({required this.api});
  final ApiClient api;
  @override
  State<_SpecPicker> createState() => _SpecPickerState();
}

class _SpecPickerState extends State<_SpecPicker> {
  _SpecStep _step = _SpecStep.list;
  List<(String, Spec)> _aliases = const [];
  List<Spec>? _recent;
  List<MaterialKind> _types = const [];
  MaterialKind? _type;
  final _attrs = <String, String>{};
  final _alias = TextEditingController();
  Timer? _debounce;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _search('');
    widget.api.get('/api/sc/templates').then((r) {
      if (mounted) setState(() => _types = [for (final m in asMapList(asMap(r)['materials'])) MaterialKind.fromJson(m)]);
    }).catchError((Object _) {});
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _alias.dispose();
    super.dispose();
  }

  void _search(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 200), () async {
      try {
        final r = asMap(await widget.api.get('/api/sc/specs?q=${Uri.encodeQueryComponent(q)}'));
        if (!mounted) return;
        setState(() {
          _aliases = [for (final a in asMapList(r['aliases'])) (asStr(a['alias']), Spec.fromJson(asMap(a['spec'])))];
          _recent = [for (final s in asMapList(r['recent'])) Spec.fromJson(s)];
        });
      } catch (_) {
        if (mounted) setState(() => _recent = const []);
      }
    });
  }

  Future<void> _resolve(Map<String, dynamic> body) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = ResolvedSpec.fromJson(asMap(await widget.api.post('/api/sc/specs/resolve', body)));
      if (mounted) Navigator.pop(context, r);
    } on ApiException catch (e) {
      final missing = asStrList(asMap(e.body)['missing']);
      if (mounted) setState(() => _error = missing.isEmpty ? errorText(context, e) : context.t('goods_rec.missing', {'fields': missing.map((k) => context.t('goods_rec.a_$k')).join(', ')}));
    } catch (e) {
      if (mounted) setState(() => _error = errorText(context, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _backTitle(BuildContext context, String title, VoidCallback back) => Row(children: [
        IconButton(tooltip: context.t('goods_rec.back'), onPressed: back, icon: const Icon(Icons.arrow_back_rounded)),
        Expanded(child: Text(title, style: AppFonts.head(size: 20, weight: FontWeight.w700))),
      ]);

  @override
  Widget build(BuildContext context) {
    final lang = context.i18n.lang;
    switch (_step) {
      case _SpecStep.list:
        return SheetBody(title: context.t('goods_rec.pick_material'), children: [
          _searchField(key: const ValueKey('spec-search'), hint: context.t('goods_rec.search_ph'), onChanged: _search),
          const SizedBox(height: 14),
          if (_aliases.isNotEmpty) ...[
            FieldLabel(context.t('goods_rec.your_names')),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final (alias, spec) in _aliases)
                ActionChip(
                  label: Text(alias),
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  onPressed: _busy ? null : () => _resolve({'material_type_id': spec.materialTypeId, 'attrs': spec.attrs}),
                ),
            ]),
            const SizedBox(height: 14),
          ],
          if (_recent == null)
            const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()))
          else if (_recent!.isNotEmpty) ...[
            FieldLabel(context.t('goods_rec.recent')),
            _listBox([
              for (final s in _recent!)
                _Row(key: ValueKey('spec:${s.id}'), title: s.label, onTap: _busy ? null : () => _resolve({'material_type_id': s.materialTypeId, 'attrs': s.attrs})),
            ]),
          ],
          if (_error != null) ErrorLine(_error!),
          const SizedBox(height: 12),
          PillButton(key: const ValueKey('spec-new'), label: context.t('goods_rec.new_material'), icon: Icons.add_rounded, variant: PillVariant.secondary, expand: true, onPressed: () => setState(() => _step = _SpecStep.kind)),
        ]);
      case _SpecStep.kind:
        return Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 20, 20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _backTitle(context, context.t('goods_rec.what_kind'), () => setState(() => _step = _SpecStep.list)),
            const SizedBox(height: 8),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(left: 12),
                child: _listBox([
                  for (final m in _types)
                    _Row(
                      key: ValueKey('kind:${m.id}'),
                      title: m.label(lang),
                      sub: m.units.take(2).join(' · '),
                      onTap: () => setState(() {
                        _type = m;
                        _attrs.clear();
                        _step = _SpecStep.attrs;
                      }),
                    ),
                ]),
              ),
            ),
          ]),
        );
      case _SpecStep.attrs:
        final m = _type!;
        return Padding(
          padding: EdgeInsets.fromLTRB(8, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _backTitle(context, m.label(lang), () => setState(() => _step = _SpecStep.kind)),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(left: 12, top: 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  for (final a in m.attrs) ...[
                    FieldLabel(context.t('goods_rec.a_${a.key}'), hint: a.required ? context.t('goods_rec.required') : null),
                    if (a.type == 'enum')
                      ChoiceRow<String>(keyPrefix: 'attr:${a.key}', options: a.options, selected: _attrs[a.key], label: (v) => v, onSelected: (v) => setState(() => _attrs[a.key] = v))
                    else
                      TextField(
                        key: ValueKey('attr:${a.key}'),
                        keyboardType: a.type == 'number' ? const TextInputType.numberWithOptions(decimal: true) : TextInputType.text,
                        onChanged: (v) => _attrs[a.key] = v,
                      ),
                    const SizedBox(height: 14),
                  ],
                  TextField(controller: _alias, decoration: InputDecoration(labelText: context.t('goods_rec.alias'), hintText: context.t('goods_rec.alias_ph'))),
                  if (_error != null) ErrorLine(_error!),
                  const SizedBox(height: 16),
                  PillButton(
                    key: const ValueKey('spec-use'),
                    label: context.t('goods_rec.use'),
                    large: true,
                    expand: true,
                    loading: _busy,
                    onPressed: () => _resolve({
                      'material_type_id': m.id,
                      'attrs': {for (final e in _attrs.entries) if (e.value.trim().isNotEmpty) e.key: e.value.trim()},
                      if (_alias.text.trim().isNotEmpty) 'alias': _alias.text.trim(),
                    }),
                  ),
                ]),
              ),
            ),
          ]),
        );
    }
  }
}

// ── My stock ────────────────────────────────────────────────────────────────

/// Where a stock row is: "at my unit", the place, or "with {name}".
String stockWhere(BuildContext context, StockRow r) => r.withName != null ? context.t('goods_rec.with_name', {'name': r.withName!}) : r.place ?? context.t('goods_rec.at_unit');

/// [rows] already filtered to what this record may draw from; [taken] are rows already on the form.
Future<StockRow?> showStockPicker(BuildContext context, {required List<StockRow> rows, Set<String> taken = const {}}) => _sheet<StockRow>(
      context,
      Builder(
        builder: (context) => SheetBody(title: context.t('goods_rec.pick_stock'), children: [
          if (rows.isEmpty)
            Text(context.t('goods_rec.nothing'), style: AppFonts.body(size: 14.5, color: AppColors.ink2))
          else
            _listBox([
              for (final r in rows)
                Opacity(
                  opacity: taken.contains(r.id) ? 0.5 : 1,
                  child: _Row(
                    key: ValueKey('stock:${r.id}'),
                    title: [r.spec?.label ?? '', if (r.grade != 'A') context.t('goods_rec.g_${r.grade}')].join(' · '),
                    sub: [if (r.lot != null) r.lot!, stockWhere(context, r)].join(' · '),
                    trailing: goodsQty(r.qty, r.dim),
                    onTap: taken.contains(r.id) ? null : () => Navigator.pop(context, r),
                  ),
                ),
            ]),
        ]),
      ),
    );

// ── Open job (Got back from work) ───────────────────────────────────────────

/// Jobs still out (GET /api/sc/goods/coming rows); returns the picked job's id.
Future<String?> showJobPicker(BuildContext context, {required List<Map<String, dynamic>> jobs}) => _sheet<String>(
      context,
      Builder(
        builder: (context) {
          final lang = context.i18n.lang;
          return SheetBody(title: context.t('goods_rec.pick_job'), children: [
            if (jobs.isEmpty)
              Text(context.t('goods_rec.no_open_jobs'), style: AppFonts.body(size: 15, color: AppColors.ink2))
            else
              _listBox([
                for (final j in jobs)
                  _Row(
                    key: ValueKey('job:${j['id']}'),
                    title: asStr(j['name']),
                    sub: '${asStr(j['inputLabel'])} · ${context.t('goods_rec.since', {'date': goodsDate(asStrOrNull(j['since']), lang)})}',
                    onTap: () => Navigator.pop(context, asStr(j['id'])),
                  ),
              ]),
          ]);
        },
      ),
    );
