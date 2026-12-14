// "Rate {name}" card after an order closes: one star row per question (pre-filled where the server already
// knows the score), "would you trade again?", an optional comment → POST /api/ratings. Mirrors
// web/src/cards/Rating.tsx + RatingSheet.tsx.
import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../cards/card_payload.dart';
import '../../i18n/i18n.dart';
import '../../theme/tokens.dart';
import '../ui.dart';
import 'card_ctx.dart';

class RatingCardView extends StatefulWidget {
  const RatingCardView({super.key, required this.payload, required this.ctx});
  final RatingCard payload;
  final CardCtx ctx;
  @override
  State<RatingCardView> createState() => _RatingCardViewState();
}

class _RatingCardViewState extends State<RatingCardView> {
  late final Map<String, int> _scores = {
    for (final q in widget.payload.questions)
      if (q.auto != null) q.id: q.auto!.round().clamp(1, 5),
  };
  bool? _again;
  final _comment = TextEditingController();
  bool _busy = false;
  String? _error;
  double? _ratedAvg;

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  RatingCard get p => widget.payload;
  bool get _complete => p.questions.every((q) => (_scores[q.id] ?? 0) >= 1) && _again != null;
  double get _avg => p.questions.isEmpty ? 0 : p.questions.fold<int>(0, (s, q) => s + (_scores[q.id] ?? 0)) / p.questions.length;

  Future<void> _submit() async {
    if (!_complete || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.ctx.api.post('/api/ratings', {
        'orderId': p.orderId,
        'scores': _scores,
        'wouldRepeat': _again,
        if (_comment.text.trim().isNotEmpty) 'comment': _comment.text.trim(),
      });
      if (!mounted) return;
      setState(() => _ratedAvg = _avg);
      widget.ctx.refresh();
    } catch (e) {
      if (!mounted) return;
      // Rated already (e.g. from the web app): show it as done.
      if (e is ApiException && (e.serverMessage ?? '').toLowerCase().contains('already')) {
        setState(() => _ratedAvg = _avg);
      } else {
        setState(() => _error = errorText(context, e));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_ratedAvg != null) {
      final n = (_ratedAvg! * 10).round() / 10;
      return _DoneLine(title: context.t('rating.you_rated', {'n': n == n.roundToDouble() ? n.toInt() : n}), name: p.rateeName, sub: context.t('rating.thanks_rating'));
    }
    if (widget.ctx.ratedOrders.contains(p.orderId)) return _DoneLine(title: context.t('rating.rated_plain'), name: p.rateeName);

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 340),
      child: Surface(
        radius: AppRadius.lg,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const IconTile(icon: Icons.star_rounded, size: 32, round: true, bg: AppColors.accentTint, fg: AppColors.accentInk),
            const SizedBox(width: 8),
            Text(context.t('rating.rate_now'), style: AppFonts.body(size: 13, weight: FontWeight.w600, color: AppColors.accentInk)),
          ]),
          const SizedBox(height: 8),
          Text(context.t('rating.rate_title', {'name': p.rateeName}), style: AppFonts.head(size: 17, weight: FontWeight.w600)),
          const SizedBox(height: 10),
          for (final q in p.questions) ...[
            Text(q.label, style: AppFonts.body(size: 14, weight: FontWeight.w500)),
            StarRow(key: ValueKey('stars:${q.id}'), label: q.label, value: _scores[q.id] ?? 0, onChanged: (n) => setState(() => _scores[q.id] = n)),
            const SizedBox(height: 6),
          ],
          const SizedBox(height: 4),
          Text(context.t(p.rateSeller ? 'rating.would_repeat_seller' : 'rating.would_repeat_buyer'), style: AppFonts.body(size: 14, weight: FontWeight.w500)),
          const SizedBox(height: 6),
          Row(children: [
            for (final yes in [true, false]) ...[
              Expanded(
                child: ChoiceChip(
                  key: ValueKey('again:$yes'),
                  label: SizedBox(width: double.infinity, child: Text(context.t(yes ? 'rating.yes' : 'rating.no'), textAlign: TextAlign.center)),
                  selected: _again == yes,
                  onSelected: (_) => setState(() => _again = yes),
                  selectedColor: AppColors.primaryTint,
                  showCheckmark: false,
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  shape: const StadiumBorder(side: BorderSide(color: AppColors.line)),
                ),
              ),
              if (yes) const SizedBox(width: 8),
            ],
          ]),
          const SizedBox(height: 10),
          TextField(controller: _comment, minLines: 1, maxLines: 3, decoration: InputDecoration(hintText: context.t('rating.comment'))),
          if (_error != null) ErrorLine(_error!),
          const SizedBox(height: 12),
          PillButton(
            key: const ValueKey('rating-submit'),
            label: context.t('rating.submit'),
            expand: true,
            loading: _busy,
            onPressed: _complete ? _submit : null,
          ),
        ]),
      ),
    );
  }
}

/// Five tappable stars (48 px targets).
class StarRow extends StatelessWidget {
  const StarRow({super.key, required this.label, required this.value, required this.onChanged});
  final String label;
  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => Semantics(
        label: label,
        value: '$value/5',
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          for (var n = 1; n <= 5; n++)
            IconButton(
              key: ValueKey('star:$n'),
              tooltip: '$n',
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              padding: EdgeInsets.zero,
              onPressed: () => onChanged(n),
              icon: Icon(n <= value ? Icons.star_rounded : Icons.star_outline_rounded, size: 30, color: n <= value ? AppColors.accent : AppColors.faint),
            ),
        ]),
      );
}

class _DoneLine extends StatelessWidget {
  const _DoneLine({required this.title, required this.name, this.sub});
  final String title;
  final String name;
  final String? sub;
  @override
  Widget build(BuildContext context) => ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: Surface(
          radius: AppRadius.lg,
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            const IconTile(icon: Icons.star_rounded, size: 32, round: true, bg: AppColors.accentTint, fg: AppColors.accentInk),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text.rich(TextSpan(children: [
                  TextSpan(text: title, style: AppFonts.body(size: 14, weight: FontWeight.w600)),
                  TextSpan(text: ' · $name', style: AppFonts.body(size: 14, color: AppColors.ink2)),
                ])),
                if (sub != null) Text(sub!, style: AppFonts.body(size: 12, color: AppColors.meta)),
              ]),
            ),
          ]),
        ),
      );
}
