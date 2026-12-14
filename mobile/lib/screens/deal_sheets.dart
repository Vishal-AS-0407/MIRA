// Bottom sheets opened from the deal chat's ⋮ menu (mirrors web/src/screens/DealScreen.tsx):
// request a sample (sizes + note → POST /api/samples) and get help (with an open order: report a problem on it →
// POST /api/orders/:id/event; without one: hand the chat to the Trade Desk through Mira → POST /api/mira/turn).
import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../i18n/i18n.dart';
import '../theme/tokens.dart';
import '../widgets/cards/deal_cards.dart' show SheetBody;
import '../widgets/ui.dart';

const sampleSizes = ['S', 'M', 'L', 'XL', 'XXL', '3XL'];

/// Returns true when the request was sent.
Future<bool> showSampleSheet(BuildContext context, {required ApiClient api, required String conversationId, String? listingId}) async =>
    await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _SampleSheet(api: api, conversationId: conversationId, listingId: listingId),
    ) ??
    false;

/// [order] is the newest open order in the chat (`{id, code, title}`), or null.
Future<bool> showHelpSheet(BuildContext context, {required ApiClient api, required String conversationId, Map<String, dynamic>? order}) async =>
    await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _HelpSheet(api: api, conversationId: conversationId, order: order),
    ) ??
    false;

class _SampleSheet extends StatefulWidget {
  const _SampleSheet({required this.api, required this.conversationId, this.listingId});
  final ApiClient api;
  final String conversationId;
  final String? listingId;
  @override
  State<_SampleSheet> createState() => _SampleSheetState();
}

class _SampleSheetState extends State<_SampleSheet> {
  final _sizes = <String>{'M', 'L', 'XL'};
  final _note = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.api.post('/api/samples', {
        'conversationId': widget.conversationId,
        'sizes': sampleSizes.where(_sizes.contains).toList(),
        'note': _note.text.trim(),
        if (widget.listingId != null) 'listingId': widget.listingId,
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = errorText(context, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => SheetBody(
        title: context.t('deal.request_sample'),
        children: [
          Text(context.t('deal.sample_sizes'), style: AppFonts.body(size: 13, weight: FontWeight.w500, color: AppColors.ink2)),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final s in sampleSizes)
              FilterChip(
                key: ValueKey('size:$s'),
                label: Text(s, style: AppFonts.body(size: 14, weight: FontWeight.w600, color: _sizes.contains(s) ? AppColors.white : AppColors.ink2)),
                selected: _sizes.contains(s),
                showCheckmark: false,
                selectedColor: AppColors.primary,
                backgroundColor: AppColors.surface,
                materialTapTargetSize: MaterialTapTargetSize.padded,
                shape: const StadiumBorder(side: BorderSide(color: AppColors.line)),
                onSelected: (on) => setState(() => on ? _sizes.add(s) : _sizes.remove(s)),
              ),
          ]),
          const SizedBox(height: 16),
          TextField(
            controller: _note,
            minLines: 2,
            maxLines: 4,
            decoration: InputDecoration(labelText: context.t('deal.sample_note')),
          ),
          if (_error != null) ErrorLine(_error!),
          const SizedBox(height: 16),
          PillButton(
            key: const ValueKey('sample-send'),
            label: context.t('deal.send_request'),
            icon: Icons.send_rounded,
            large: true,
            expand: true,
            loading: _busy,
            onPressed: _sizes.isEmpty ? null : _send,
          ),
        ],
      );
}

class _HelpSheet extends StatefulWidget {
  const _HelpSheet({required this.api, required this.conversationId, this.order});
  final ApiClient api;
  final String conversationId;
  final Map<String, dynamic>? order;
  @override
  State<_HelpSheet> createState() => _HelpSheetState();
}

class _HelpSheetState extends State<_HelpSheet> {
  late final List<String> _reasons = widget.order != null
      ? const ['problem_short', 'problem_damaged', 'problem_colour', 'problem_quality', 'problem_payment', 'problem_other']
      : const ['problem_payment', 'problem_quality', 'problem_other'];
  late String _reason = _reasons.first;
  final _note = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final order = widget.order;
      if (order != null) {
        await widget.api.post('/api/orders/${Uri.encodeComponent('${order['id']}')}/event', {
          'type': 'problem',
          'payload': {'reason': _reason.replaceFirst('problem_', ''), 'note': _note.text.trim(), 'conversationId': widget.conversationId},
        });
      } else {
        // No order yet: Mira's "talk to a person" path opens a Trade Desk ticket.
        await widget.api.post('/api/mira/turn', {'chipId': 'home:human'});
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = errorText(context, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final order = widget.order;
    return SheetBody(
      title: context.t(order != null ? 'deal.report_problem' : 'deal.trade_desk'),
      sub: order == null ? null : '${order['code'] ?? ''} · ${order['title'] ?? ''}',
      children: [
        Text(context.t('deal.problem_what'), style: AppFonts.body(size: 13, weight: FontWeight.w500, color: AppColors.ink2)),
        const SizedBox(height: 8),
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          childAspectRatio: 3.2,
          children: [
            for (final r in _reasons)
              Surface(
                key: ValueKey('reason:$r'),
                radius: AppRadius.md,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                color: _reason == r ? AppColors.primaryTint : AppColors.surface,
                borderColor: _reason == r ? AppColors.primary : AppColors.line,
                onTap: () => setState(() => _reason = r),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    context.t('deal.$r'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppFonts.body(size: 14, weight: FontWeight.w500, color: _reason == r ? AppColors.primary : AppColors.ink2),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 16),
        TextField(controller: _note, minLines: 2, maxLines: 4, decoration: InputDecoration(labelText: context.t('deal.problem_note'))),
        if (_error != null) ErrorLine(_error!),
        const SizedBox(height: 16),
        PillButton(
          key: const ValueKey('help-send'),
          label: context.t('deal.trade_desk'),
          icon: Icons.arrow_forward_rounded,
          large: true,
          expand: true,
          loading: _busy,
          onPressed: _send,
        ),
      ],
    );
  }
}
