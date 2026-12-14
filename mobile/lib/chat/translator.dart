// Translates other-language chat messages for the reader through the server
// (POST /api/translate: glossary-aware, keeps numbers, native script), with an in-memory cache.
// The server's free LLM can be slow or overloaded: a request gets [timeout], and an answer equal to the source
// (what the server returns when every model failed) counts as not translated, so the bubble offers a retry
// instead of passing the original off as a translation. Same rules as web/src/chat/translate.ts.
import 'dart:async';

import '../api/api_client.dart';
import '../api/json.dart';

class TranslateRequest {
  const TranslateRequest({required this.id, required this.text, this.from});
  final String id;
  final String text;
  final String? from;
}

class Translator {
  Translator(this._api, {this.timeout = const Duration(seconds: 15)});
  final ApiClient _api;
  final Duration timeout;
  final Map<String, String> _cache = {};

  /// Returns id → translated text for the requests that succeeded.
  Future<Map<String, String>> translate(List<TranslateRequest> items, String to) async {
    final out = <String, String>{};
    final pending = <String?, List<TranslateRequest>>{};
    for (final r in items) {
      final hit = _cache['$to|${r.text}'];
      if (hit != null) {
        out[r.id] = hit;
      } else {
        (pending[r.from] ??= []).add(r);
      }
    }
    for (final entry in pending.entries) {
      final group = entry.value;
      try {
        final res = asMap(await _api.post('/api/translate', {
          'texts': group.map((r) => r.text).toList(),
          'to': to,
          if (entry.key != null && entry.key != 'auto') 'from': entry.key,
        }).timeout(timeout));
        final list = asList(res['translations']);
        for (var i = 0; i < group.length && i < list.length; i++) {
          final tr = asStrOrNull(list[i]);
          if (tr == null || tr.trim().isEmpty || !isDifferent(tr, group[i].text)) continue;
          _cache['$to|${group[i].text}'] = tr;
          out[group[i].id] = tr;
        }
      } catch (_) {
        // Leave these untranslated; the bubble offers a retry.
      }
    }
    return out;
  }
}

final _scripts = <(RegExp, String)>[
  (RegExp(r'[\u0B80-\u0BFF]'), 'ta'),
  (RegExp(r'[\u0900-\u097F]'), 'hi'),
  (RegExp(r'[\u0C00-\u0C7F]'), 'te'),
  (RegExp(r'[\u0C80-\u0CFF]'), 'kn'),
  (RegExp(r'[\u0D00-\u0D7F]'), 'ml'),
  (RegExp(r'[\u0980-\u09FF]'), 'bn'),
  (RegExp(r'[\u0B00-\u0B7F]'), 'or'),
  (RegExp(r'[\u0A80-\u0AFF]'), 'gu'),
];

/// The language a message is written in, from its script (Tamil script → 'ta', Devanagari → 'hi', …); [hint]
/// breaks the Devanagari tie for Marathi. Latin-script text (English, Hinglish, Tanglish) → null. Same as the
/// web's scriptLang in web/src/chat/translate.ts.
String? scriptLang(String text, [String? hint]) {
  String? best;
  var most = 0;
  for (final (re, lang) in _scripts) {
    final n = re.allMatches(text).length;
    if (n > most) {
      most = n;
      best = lang;
    }
  }
  if (best == 'hi' && hint == 'mr') return 'mr';
  return best;
}

/// True when a translation adds something (not just case / spacing differences).
bool isDifferent(String translated, String original) {
  String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
  return norm(translated) != norm(original);
}
