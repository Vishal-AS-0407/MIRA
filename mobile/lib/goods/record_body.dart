// Request bodies for the Goods recording endpoints, kept free of widgets so they can be tested against the server's
// schemas (server/src/sc/records.ts sendBody / returnBody / receive-first, server/src/sc/trade.ts tradeBody), plus
// the unit and balance maths the forms show (shared/sc/units.ts toBase, shared/sc/conservation.ts approxPending).
import 'dart:math';

import '../api/api_client.dart';
import '../api/json.dart';
import 'goods_models.dart';

/// Units whose size depends on the material (a roll of fabric, a cone of thread): the forms don't offer them.
const contextualUnits = {'rolls', 'cones', 'bundles', 'bags', 'boxes'};
List<String> pickableUnits(List<String> units) => units.where((u) => !contextualUnits.contains(u)).toList();

const grades = ['A', 'B', 'rework', 'reject'];

const _unitFactor = <String, (String, int)>{
  'g': ('mass', 1), 'kg': ('mass', 1000), 't': ('mass', 1000000),
  'pcs': ('count', 1), 'sets': ('count', 1), 'dozen': ('count', 12), 'gross': ('count', 144),
  'cm': ('length', 1), 'm': ('length', 100),
};

/// [value] in [unit] as base units of [dim] (grams, pieces, centimetres); null for a unit of another dimension.
int? toBase(num value, String unit, String dim) {
  final f = _unitFactor[unit];
  if (f == null || f.$1 != dim || value < 0) return null;
  return (value * f.$2).round();
}

/// A typed quantity: digits and one dot only, positive; null otherwise.
double? parseQty(String text) {
  final v = double.tryParse(text.trim());
  return v == null || v <= 0 ? null : v;
}

/// Rupees typed by the owner → paise; null when empty or zero.
int? ratePaise(String text) {
  final v = parseQty(text);
  return v == null ? null : (v * 100).round();
}

final _rand = Random();

/// Idempotency key for one save (the server ignores a second POST with the same id). 8–40 characters.
String newClientId() => 'm${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}${_rand.nextInt(1 << 30).toRadixString(36)}';

/// YYYY-MM-DD for a picked date.
String ymd(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// One line of a form: a material named (spec) or a row picked from my stock (holding).
class RecordLine {
  RecordLine({this.spec, this.holding, this.qty = '', this.unit = '', this.lot = '', this.grade = 'A', this.theyFigure = ''});
  ResolvedSpec? spec;
  StockRow? holding;
  String qty;
  String unit;
  String lot;
  String grade;

  /// Their figure, when it differs: "they told me they got" (send) or "their bill says" (buy).
  String theyFigure;

  String? get specId => holding?.spec?.id ?? spec?.spec.id;
  List<String> get units => pickableUnits(holding?.units ?? spec?.units ?? const []);
  bool get ready => specId != null && parseQty(qty) != null && unit.isNotEmpty;
}

String? _text(String s) => s.trim().isEmpty ? null : s.trim();

/// POST /api/sc/movements/send.
Map<String, dynamic> sendBody({
  required Party to,
  required String processKey,
  required List<RecordLine> lines,
  required String clientId,
  String? expectedAt,
  String dc = '',
  String note = '',
  String rate = '',
  bool owner = false,
  String? untrackedReason,
}) =>
    {
      'to': to.ref,
      'process_key': processKey,
      'client_id': clientId,
      'lines': [
        for (final l in lines)
          {
            'spec_id': l.specId,
            'qty': parseQty(l.qty),
            'unit': l.unit,
            if (_text(l.lot) != null) 'lot': _text(l.lot),
            if (parseQty(l.theyFigure) != null) 'they_got': parseQty(l.theyFigure),
          },
      ],
      'expected_at': ?expectedAt,
      if (_text(dc) != null) 'dc_no': _text(dc),
      if (_text(note) != null) 'note': _text(note),
      if (owner && ratePaise(rate) != null) 'rate_paise': ratePaise(rate),
      if (untrackedReason != null) ...{'allow_untracked': true, 'untracked_reason': untrackedReason},
    };

/// POST /api/sc/jobs/:id/return (one line, as on the web).
Map<String, dynamic> gotBackBody({
  required RecordLine line,
  required String clientId,
  required bool last,
  String rolls = '',
  bool unprocessed = false,
  int? rate,
}) =>
    {
      'client_id': clientId,
      'last': last,
      'lines': [
        {
          'spec_id': line.specId,
          'qty': parseQty(line.qty),
          'unit': line.unit,
          'grade': line.grade,
          if ((int.tryParse(rolls.trim()) ?? 0) > 0) 'rolls': int.parse(rolls.trim()),
          if (parseQty(line.theyFigure) != null) 'they_sent': parseQty(line.theyFigure),
          if (unprocessed) 'unprocessed': true,
        },
      ],
      'rate_paise': ?rate,
    };

/// POST /api/sc/movements/receive-first.
Map<String, dynamic> receiveFirstBody({required Party from, required String processKey, required RecordLine line, required String clientId, String dc = ''}) => {
      'from': from.ref,
      'process_key': processKey,
      'client_id': clientId,
      'lines': [
        {'spec_id': line.specId, 'qty': parseQty(line.qty), 'unit': line.unit, if (_text(line.lot) != null) 'lot': _text(line.lot)},
      ],
      if (_text(dc) != null) 'dc_no': _text(dc),
    };

/// POST /api/sc/movements/trade: sell, return to supplier, samples, move, buy, buyer returned, collect.
Map<String, dynamic> tradeBody({
  required String kind,
  required List<RecordLine> lines,
  required String clientId,
  Party? party,
  String? toPlaceId,
  bool inPlace = false,
  String? returnableUntil,
  String dc = '',
  String rate = '',
  bool owner = false,
  String? untrackedReason,
}) {
  final holder = lines.map((l) => l.holding).whereType<StockRow>().firstOrNull;
  return {
    'kind': kind,
    'client_id': clientId,
    'party': ?party?.ref,
    if (holder?.withParty != null) 'from_party': holder!.withParty,
    if (holder != null && holder.withParty == null && holder.placeId != null) 'from_place_id': holder.placeId,
    'to_place_id': ?toPlaceId,
    if (inPlace) 'in_place': true,
    if (kind == 'returnable_sample' && returnableUntil != null) 'returnable_until': returnableUntil,
    if (_text(dc) != null) 'dc_no': _text(dc),
    if (owner && ratePaise(rate) != null) 'rate_paise': ratePaise(rate),
    if (untrackedReason != null) ...{'allow_untracked': true, 'untracked_reason': untrackedReason},
    'lines': [
      for (final l in lines)
        {
          'spec_id': l.specId,
          'qty': parseQty(l.qty),
          'unit': l.unit,
          'grade': l.holding?.grade ?? l.grade,
          if (l.holding != null) ...{'holding_id': l.holding!.id, if (l.holding!.lot != null) 'lot': l.holding!.lot} else if (_text(l.lot) != null) 'lot': _text(l.lot),
          if (parseQty(l.theyFigure) != null) 'they_sent': parseQty(l.theyFigure),
        },
    ],
  };
}

/// What a 409 "less in stock than you are sending" says: how much is there and how much the record needs (base units).
class ShortStock {
  const ShortStock(this.available, this.needed, this.dim);
  final double available;
  final double needed;
  final String dim;
}

ShortStock? shortStockFrom(Object error) {
  if (error is! ApiException || error.status != 409) return null;
  final body = asMap(error.body);
  final lines = asMapList(body['lines']);
  if (body['code'] != 'negative' || lines.isEmpty) return null;
  return ShortStock(asDouble(lines.first['available']), asDouble(lines.first['needed']), asStr(lines.first['dim'], 'mass'));
}

/// The server's `code` on a refused save (e.g. 'they_record': the other side is on MIRA and records it).
String? errorCode(Object error) => error is ApiException ? asStrOrNull(asMap(error.body)['code']) : null;

/// What is still with the job worker after this return (shared/sc/conservation.ts approxPending): for work that
/// loses weight, outputs are scaled back up by the usual loss before they're taken off what was issued.
({int pending, bool complete}) approxPending({required double issued, required double outputs, required double lossNormPct, required String dim}) {
  final losing = lossNormPct > 0 && dim == 'mass';
  final equivalent = losing ? outputs / (1 - lossNormPct / 100) : outputs;
  final pending = max(0, (issued - equivalent).round());
  return (pending: pending, complete: pending == 0);
}

/// What a form hands back to the Goods tab after a save: the record, and until when it can be undone (ms).
class SavedRecord {
  const SavedRecord(this.movementId, this.undoUntil);
  factory SavedRecord.fromJson(Object? json) {
    final j = asMap(json);
    return SavedRecord(asStr(asMap(j['movement'])['id']), asIntOrNull(j['undo_until']));
  }
  final String movementId;
  final int? undoUntil;
}
