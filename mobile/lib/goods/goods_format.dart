// Goods quantities and dates, the same as the web (shared/sc/units.ts formatQty, web/src/screens/goods/format.ts).
// Quantities arrive in base units: grams for mass, centimetres for length, pieces for count.
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';

import '../cards/format.dart';

/// "10 kg", "1.25 kg", "198.6 kg", "12.5 m", "1,20,000 pcs".
String goodsQty(num base, String dim) {
  if (dim == 'mass') {
    final kg = double.parse((base / 1000).toStringAsFixed(base.abs() < 10000 ? 2 : 1));
    return '${_grouped(kg)} kg';
  }
  if (dim == 'length') {
    final m = base / 100;
    return '${_grouped(double.parse(m.toStringAsFixed(m == m.roundToDouble() ? 0 : 1)))} m';
  }
  return '${groupIndian(base.round())} pcs';
}

String _grouped(double v) {
  if (v == v.roundToDouble()) return groupIndian(v.round());
  final parts = v.toString().split('.');
  final whole = groupIndian(int.parse(parts[0]).abs());
  return '${v < 0 ? '-' : ''}$whole.${parts[1]}';
}

bool _datesReady = false;

/// Loads month names for every app language once (call before the first [goodsDate]).
Future<void> initGoodsDates() async {
  if (_datesReady) return;
  await initializeDateFormatting();
  _datesReady = true;
}

/// "23 Nov" / "23 நவ." from a YYYY-MM-DD business date, in [lang]; the raw date if it can't be parsed.
String goodsDate(String? ymd, String lang) {
  if (ymd == null || ymd.isEmpty) return '';
  final d = DateTime.tryParse(ymd);
  if (d == null) return ymd;
  try {
    return DateFormat('d MMM', _datesReady ? lang : 'en').format(d);
  } catch (_) {
    return DateFormat('d MMM', 'en').format(d);
  }
}
