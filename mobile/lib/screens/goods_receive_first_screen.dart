// Record → Received for work: goods arrived before the sender recorded them. From whom, which work, what came,
// lot and DC no. It links up when the sender records it. POST /api/sc/movements/receive-first.
// Mirrors web/src/screens/goods/ReceiveFirstForm.tsx.
import 'package:material_ui/material_ui.dart';

import '../api/json.dart';
import '../app_services.dart';
import '../goods/goods_models.dart';
import '../goods/record_body.dart';
import '../i18n/i18n.dart';
import '../widgets/goods_fields.dart';
import '../widgets/ui.dart';
import 'goods_pickers.dart';

class GoodsReceiveFirstScreen extends StatefulWidget {
  const GoodsReceiveFirstScreen({super.key});
  @override
  State<GoodsReceiveFirstScreen> createState() => _GoodsReceiveFirstScreenState();
}

class _GoodsReceiveFirstScreenState extends State<GoodsReceiveFirstScreen> {
  Party? _party;
  List<Process> _procs = const [];
  Process? _proc;
  final _line = RecordLine();
  final _dc = TextEditingController();
  final _cid = newClientId();
  final _feedback = GlobalKey();
  bool _busy = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        final r = asMap(await AppServices.of(context).api.get('/api/sc/templates'));
        if (mounted) setState(() => _procs = [for (final p in asMapList(r['processes'])) Process.fromJson(p)]);
      } catch (e) {
        if (mounted) setState(() => _error = e);
      }
    });
  }

  @override
  void dispose() {
    _dc.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final api = AppServices.of(context).api;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final saved = SavedRecord.fromJson(await api.post('/api/sc/movements/receive-first', receiveFirstBody(from: _party!, processKey: _proc!.key, line: _line, clientId: _cid, dc: _dc.text)));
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
    final api = AppServices.of(context).api;
    return Scaffold(
      appBar: AppBar(title: Text(context.t('goods_rec.received_first'))),
      bottomNavigationBar: SaveBar(busy: _busy, onSave: _party != null && _proc != null && _line.ready ? _save : null),
      // Built in full (not lazily) so a message at the end can be scrolled into view.
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          FieldLabel(context.t('goods_rec.from_who')),
          PickField(
            key: const ValueKey('rf-party'),
            value: _party?.name,
            placeholder: context.t('goods_rec.pick_party'),
            trailing: context.t('goods_rec.change'),
            onTap: () async {
              // Two-sided: the sender must be a business on MIRA (as on the web).
              final p = await showPartyPicker(context, api: api, businessOnly: true);
              if (p != null) setState(() => _party = p);
            },
          ),
          const SizedBox(height: 20),
          FieldLabel(context.t('goods_rec.work')),
          if (_procs.isEmpty && _error == null) const LinearProgressIndicator(),
          ChoiceRow<Process>(keyPrefix: 'work', id: (p) => p.key, options: _procs, selected: _proc, label: (p) => processName(context, p.key, p.labels), onSelected: (p) => setState(() => _proc = p)),
          const SizedBox(height: 20),
          RecordLineCard(
            line: _line,
            index: 0,
            onChanged: () => setState(() {}),
            onPickSpec: () async {
              final r = await showSpecPicker(context, api: api);
              if (r == null) return;
              setState(() {
                _line.spec = r;
                _line.unit = pickableUnits(r.units).firstOrNull ?? '';
              });
            },
          ),
          const SizedBox(height: 16),
          TextField(key: const ValueKey('rf-dc'), controller: _dc, decoration: InputDecoration(labelText: context.t('goods_rec.dc'))),
          Column(key: _feedback, crossAxisAlignment: CrossAxisAlignment.stretch, children: [if (_error != null) ErrorLine(errorText(context, _error))]),
        ]),
      ),
    );
  }
}
