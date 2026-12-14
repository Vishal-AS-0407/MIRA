// Shapes of the /api/sc setup and stock endpoints the recording forms read (server/src/sc/setup.ts, trade.ts,
// views.ts). Mirrors web/src/screens/goods/types.ts.
import '../api/json.dart';

/// Someone to record with: my own contact (k = 'c', may be off MIRA) or another business on MIRA (k = 'b').
class Party {
  const Party({required this.k, required this.id, required this.name, this.sub, this.onMira = false});
  factory Party.fromJson(Map<String, dynamic> j) {
    final ref = asMap(j['ref']);
    return Party(k: asStr(ref['k'], 'c'), id: asStr(ref['id']), name: asStr(j['name']), sub: asStrOrNull(j['sub']), onMira: j['onMira'] == true);
  }
  final String k;
  final String id;
  final String name;
  final String? sub;
  final bool onMira;
  Map<String, dynamic> get ref => {'k': k, 'id': id};
}

/// A material as the server stores it (content-addressed: the same fabric typed twice is one spec).
class Spec {
  const Spec({required this.id, required this.materialTypeId, required this.attrs, required this.label});
  factory Spec.fromJson(Map<String, dynamic> j) =>
      Spec(id: asStr(j['id'] ?? j['_id']), materialTypeId: asStr(j['material_type_id']), attrs: asMap(j['attrs']), label: asStr(j['label_en']));
  final String id;
  final String materialTypeId;
  final Map<String, dynamic> attrs;
  final String label;
}

/// A spec plus what it is measured in (POST /api/sc/specs/resolve).
class ResolvedSpec {
  const ResolvedSpec({required this.spec, required this.dim, required this.units});
  factory ResolvedSpec.fromJson(Map<String, dynamic> j) =>
      ResolvedSpec(spec: Spec.fromJson(asMap(j['spec'])), dim: asStr(j['dimension'], 'mass'), units: asStrList(j['units']));
  final Spec spec;
  final String dim; // mass / count / length
  final List<String> units;
}

/// One row of my stock (GET /api/sc/stock): at one of my places, or my goods kept with someone else.
class StockRow {
  const StockRow({required this.id, required this.spec, required this.dim, required this.units, this.lot, required this.grade, this.placeId, this.place, required this.qty, this.withParty, this.withName});
  factory StockRow.fromJson(Map<String, dynamic> j) {
    final w = asMapOrNull(j['with']);
    final spec = asMapOrNull(j['spec']);
    return StockRow(
      id: asStr(j['id']),
      spec: spec == null ? null : Spec.fromJson(spec),
      dim: asStr(j['dimension'], 'mass'),
      units: asStrList(j['units']),
      lot: asStrOrNull(j['lot']),
      grade: asStr(j['grade'], 'A'),
      placeId: asStrOrNull(j['place_id']),
      place: asStrOrNull(j['place']),
      qty: asDouble(j['qty']),
      withParty: w == null ? null : asMap(w['party']),
      withName: w == null ? null : asStr(w['name']),
    );
  }
  final String id;
  final Spec? spec;
  final String dim;
  final List<String> units;
  final String? lot;
  final String grade;
  final String? placeId;
  final String? place;
  final double qty; // base units
  final Map<String, dynamic>? withParty;
  final String? withName;

  /// Who holds it: me at a place, or the party it is kept with. One record draws from one holder.
  String get holderKey => withParty != null ? '${withParty!['k']}:${withParty!['id']}' : 'me:${placeId ?? ''}';
}

/// A kind of work (knitting, dyeing…) from GET /api/sc/templates.
class Process {
  const Process({required this.key, required this.labels, required this.turnaroundDays, required this.rateBasis, this.inHouseOnly = false});
  factory Process.fromJson(Map<String, dynamic> j) => Process(
        key: asStr(j['key']),
        labels: {for (final e in asMap(j['labels']).entries) e.key: '${e.value}'},
        turnaroundDays: asInt(j['default_turnaround_days']),
        rateBasis: asStr(j['rate_basis']),
        inHouseOnly: j['in_house_only'] == true,
      );
  final String key;
  final Map<String, String> labels;
  final int turnaroundDays;
  final String rateBasis;
  final bool inHouseOnly;
  String label(String lang) => labels[lang] ?? labels['en'] ?? key;
}

class AttrDef {
  const AttrDef({required this.key, required this.type, this.options = const [], this.required = false});
  factory AttrDef.fromJson(Map<String, dynamic> j) =>
      AttrDef(key: asStr(j['key']), type: asStr(j['type'], 'text'), options: asStrList(j['enum']), required: j['required'] == true);
  final String key;
  final String type; // text / number / enum
  final List<String> options;
  final bool required;
}

/// A kind of material (knit fabric, yarn, buttons…) and the attributes that name one.
class MaterialKind {
  const MaterialKind({required this.id, required this.labels, required this.units, required this.attrs});
  factory MaterialKind.fromJson(Map<String, dynamic> j) => MaterialKind(
        id: asStr(j['id']),
        labels: {for (final e in asMap(j['labels']).entries) e.key: '${e.value}'},
        units: asStrList(j['allowed_units']),
        // Only the attributes that make up the material; required ones first.
        attrs: [for (final a in asMapList(j['attributes'])) if (a['role'] == 'spec') AttrDef.fromJson(a)]..sort((a, b) => (b.required ? 1 : 0) - (a.required ? 1 : 0)),
      );
  final String id;
  final Map<String, String> labels;
  final List<String> units;
  final List<AttrDef> attrs;
  String label(String lang) => labels[lang] ?? labels['en'] ?? id;
}
