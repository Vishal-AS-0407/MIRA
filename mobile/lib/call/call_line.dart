// The centred "Voice call · 2:31" / "Missed video call" line for a CC:Call message (posted by the caller's
// call layer when a call ends; payload in shared/cards.ts CallPayload). Mirrors web/src/call/CallButtons.tsx.
import 'package:material_ui/material_ui.dart';

import '../api/json.dart';
import '../i18n/i18n.dart';
import '../theme/tokens.dart';

/// 2:31, or 1:02:03 for an hour or more (same as the web's callDuration).
String callDuration(num seconds) {
  final s = seconds.round().clamp(0, 1 << 31);
  final h = s ~/ 3600;
  final m = (s % 3600) ~/ 60;
  final r = (s % 60).toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$r' : '$m:$r';
}

/// Summary text in the reader's language.
String callSummary(BuildContext context, Map<String, dynamic> p) {
  final video = asStr(p['media']) == 'video';
  switch (asStr(p['outcome'])) {
    case 'completed':
      return context.t(video ? 'call.summary_video' : 'call.summary_voice', {'time': callDuration(asDouble(p['durationSec']))});
    case 'declined':
      return context.t('call.declined');
    default:
      return context.t(video ? 'call.missed_video' : 'call.missed_voice');
  }
}

class CallLine extends StatelessWidget {
  const CallLine({super.key, required this.payload});
  final Map<String, dynamic> payload;

  @override
  Widget build(BuildContext context) {
    final missed = asStr(payload['outcome']) != 'completed';
    final video = asStr(payload['media']) == 'video';
    final fg = missed ? AppColors.clay : AppColors.ink2;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: missed ? AppColors.clayTint : AppColors.surface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: missed ? AppColors.clay.withValues(alpha: 0.25) : AppColors.line),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(video ? Icons.videocam_rounded : Icons.call_rounded, size: 15, color: fg),
        const SizedBox(width: 6),
        Text(callSummary(context, payload), style: AppFonts.body(size: 13, weight: FontWeight.w500, color: fg)),
      ]),
    );
  }
}
