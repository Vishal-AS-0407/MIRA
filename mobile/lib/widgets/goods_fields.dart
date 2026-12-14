// Form pieces shared by the Goods recording screens: field labels, a row of choice chips, a "pick something" button
// that looks like a field, the quantity + unit row, and the save bar pinned above the system navigation.
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../goods/record_body.dart';
import '../i18n/i18n.dart';
import '../theme/tokens.dart';
import 'ui.dart';

/// Label above a field, with an optional hint on the right (wraps under it on narrow screens).
class FieldLabel extends StatelessWidget {
  const FieldLabel(this.text, {super.key, this.hint});
  final String text;
  final String? hint;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Wrap(spacing: 12, runSpacing: 2, crossAxisAlignment: WrapCrossAlignment.end, children: [
          Text(text, style: AppFonts.body(size: 13, weight: FontWeight.w600, color: AppColors.ink2)),
          if (hint != null) Text(hint!, style: AppFonts.body(size: 12.5, color: AppColors.meta)),
        ]),
      );
}

/// Single choice among a few options, as chips (44 px tall, wraps onto more lines).
class ChoiceRow<T> extends StatelessWidget {
  const ChoiceRow({super.key, required this.options, required this.selected, required this.label, required this.onSelected, this.keyPrefix = 'choice', this.id});
  final List<T> options;

  /// Stable id of an option for its widget key (defaults to toString, fine for strings and enums).
  final String Function(T)? id;
  final T? selected;
  final String Function(T) label;
  final ValueChanged<T> onSelected;
  final String keyPrefix;
  @override
  Widget build(BuildContext context) => Wrap(spacing: 8, runSpacing: 8, children: [
        for (final o in options)
          ChoiceChip(
            key: ValueKey('$keyPrefix:${id?.call(o) ?? o}'),
            label: Text(label(o)),
            selected: o == selected,
            showCheckmark: false,
            selectedColor: AppColors.primary,
            backgroundColor: AppColors.surface,
            labelStyle: AppFonts.body(size: 14, weight: FontWeight.w600, color: o == selected ? AppColors.white : AppColors.ink),
            materialTapTargetSize: MaterialTapTargetSize.padded,
            shape: StadiumBorder(side: BorderSide(color: o == selected ? AppColors.primary : AppColors.lineStrong)),
            onSelected: (_) => onSelected(o),
          ),
      ]);
}

/// Looks like a field; opens a picker. Shows [value] in bold, or [placeholder] in grey.
class PickField extends StatelessWidget {
  const PickField({super.key, required this.value, required this.placeholder, required this.onTap, this.trailing});
  final String? value;
  final String placeholder;
  final VoidCallback onTap;
  final String? trailing;
  @override
  Widget build(BuildContext context) => Material(
        color: AppColors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: AppColors.lineStrong)),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(children: [
                Expanded(
                  child: Text(value ?? placeholder,
                      style: value == null ? AppFonts.body(size: 16, color: AppColors.meta) : AppFonts.body(size: 16, weight: FontWeight.w600)),
                ),
                if (value != null && trailing != null)
                  Text(trailing!, style: AppFonts.body(size: 14, weight: FontWeight.w600, color: AppColors.primary))
                else
                  const Icon(Icons.chevron_right_rounded, color: AppColors.meta),
              ]),
            ),
          ),
        ),
      );
}

/// Decimal-only text field (digits and a dot).
class NumberField extends StatelessWidget {
  const NumberField({super.key, required this.controller, this.label, this.hint, this.suffix, this.onChanged, this.integer = false, this.prefix});
  final TextEditingController controller;
  final String? label;
  final String? hint;
  final String? suffix;
  final String? prefix;
  final ValueChanged<String>? onChanged;
  final bool integer;
  @override
  Widget build(BuildContext context) => TextField(
        controller: controller,
        keyboardType: TextInputType.numberWithOptions(decimal: !integer),
        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(integer ? r'\d' : r'[\d.]'))],
        onChanged: onChanged,
        decoration: InputDecoration(labelText: label, hintText: hint, suffixText: suffix, prefixText: prefix),
      );
}

/// Quantity field next to the units of this material, as chips.
class QtyUnitRow extends StatelessWidget {
  const QtyUnitRow({super.key, required this.qty, required this.units, required this.unit, required this.onUnit, required this.onQty, this.keyPrefix = 'line'});
  final TextEditingController qty;
  final List<String> units;
  final String unit;
  final ValueChanged<String> onUnit;
  final ValueChanged<String> onQty;
  final String keyPrefix;
  @override
  Widget build(BuildContext context) => Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        SizedBox(
          width: 132,
          child: NumberField(key: ValueKey('$keyPrefix:qty'), controller: qty, label: context.t('goods_rec.qty'), onChanged: onQty),
        ),
        ChoiceRow<String>(keyPrefix: '$keyPrefix:unit', options: units, selected: unit, label: (u) => u, onSelected: onUnit),
      ]);
}

/// Grade chips: good, B grade, rework, reject.
class GradeRow extends StatelessWidget {
  const GradeRow({super.key, required this.grade, required this.onGrade, this.keyPrefix = 'grade'});
  final String grade;
  final ValueChanged<String> onGrade;
  final String keyPrefix;
  @override
  Widget build(BuildContext context) => ChoiceRow<String>(keyPrefix: keyPrefix, options: grades, selected: grade, label: (g) => context.t('goods_rec.g_$g'), onSelected: onGrade);
}

/// The Save button, pinned to the bottom above the system navigation and the keyboard.
class SaveBar extends StatelessWidget {
  const SaveBar({super.key, required this.onSave, required this.busy});
  final VoidCallback? onSave;
  final bool busy;
  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: const BoxDecoration(color: AppColors.surface, border: Border(top: BorderSide(color: AppColors.line))),
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          child: PillButton(key: const ValueKey('record-save'), label: context.t('goods_rec.save'), large: true, expand: true, loading: busy, onPressed: onSave),
        ),
      );
}

/// A date field: shows the picked date (or the hint) and opens the date picker.
class DateField extends StatelessWidget {
  const DateField({super.key, required this.value, required this.onPick, this.placeholder = ''});
  final String? value; // YYYY-MM-DD
  final ValueChanged<String> onPick;
  final String placeholder;
  @override
  Widget build(BuildContext context) => PickField(
        value: value,
        placeholder: placeholder,
        onTap: () async {
          final now = DateTime.now();
          final d = await showDatePicker(
            context: context,
            initialDate: value == null ? now : DateTime.tryParse(value!) ?? now,
            firstDate: DateTime(now.year, now.month, now.day),
            lastDate: now.add(const Duration(days: 365)),
          );
          if (d != null) onPick(ymd(d));
        },
      );
}

/// "You have 120 kg in stock; this uses 150 kg." Owners may record anyway with a reason; staff are told only the
/// owner can.
class ShortStockBox extends StatefulWidget {
  const ShortStockBox({super.key, required this.text, required this.owner, required this.busy, required this.onRecordAnyway});
  final String text;
  final bool owner;
  final bool busy;
  final ValueChanged<String> onRecordAnyway;
  @override
  State<ShortStockBox> createState() => _ShortStockBoxState();
}

class _ShortStockBoxState extends State<ShortStockBox> {
  final _reason = TextEditingController();
  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Container(
        key: const ValueKey('short-stock'),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: AppColors.accentTint, borderRadius: BorderRadius.circular(16)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(widget.text, style: AppFonts.body(size: 15, weight: FontWeight.w600, color: AppColors.accentInk)),
          const SizedBox(height: 10),
          if (widget.owner) ...[
            TextField(
              key: const ValueKey('short-reason'),
              controller: _reason,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(labelText: context.t('goods_rec.reason'), hintText: context.t('goods_rec.reason_ph')),
            ),
            const SizedBox(height: 10),
            PillButton(
              key: const ValueKey('record-anyway'),
              label: context.t('goods_rec.record_anyway'),
              variant: PillVariant.secondary,
              loading: widget.busy,
              onPressed: _reason.text.trim().length < 3 ? null : () => widget.onRecordAnyway(_reason.text.trim()),
            ),
          ] else
            Text(context.t('goods_rec.owner_only_override'), style: AppFonts.body(size: 14, color: AppColors.ink2)),
        ]),
      );
}

/// A kind of work in the app language: the app's own word when it has one, else the server's label.
String processName(BuildContext context, String key, Map<String, String> labels) {
  final own = context.t('goods.p_$key');
  if (own != 'goods.p_$key') return own;
  return labels[context.i18n.lang] ?? labels['en'] ?? key;
}

/// One line of a record: the material (or the stock row it comes from), quantity and unit, and the optional lot,
/// grade and "their figure". Owns its text controllers; writes every change back into [line].
class RecordLineCard extends StatefulWidget {
  const RecordLineCard({
    super.key,
    required this.line,
    required this.index,
    required this.onPickSpec,
    required this.onChanged,
    this.onRemove,
    this.holdingTitle,
    this.holdingSub,
    this.showLot = true,
    this.showGrade = false,
    this.theyLabel,
    this.theyHint,
  });
  final RecordLine line;
  final int index;
  final VoidCallback onPickSpec;
  final VoidCallback onChanged;
  final VoidCallback? onRemove;
  final String? holdingTitle;
  final String? holdingSub;
  final bool showLot;
  final bool showGrade;
  final String? theyLabel;
  final String? theyHint;
  @override
  State<RecordLineCard> createState() => _RecordLineCardState();
}

class _RecordLineCardState extends State<RecordLineCard> {
  late final _qty = TextEditingController(text: widget.line.qty);
  late final _lot = TextEditingController(text: widget.line.lot);
  late final _they = TextEditingController(text: widget.line.theyFigure);

  @override
  void dispose() {
    _qty.dispose();
    _lot.dispose();
    _they.dispose();
    super.dispose();
  }

  void _set(void Function(RecordLine l) f) {
    setState(() => f(widget.line));
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.line;
    final i = widget.index;
    final picked = l.spec != null || l.holding != null;
    return Container(
      key: ValueKey('line:$i'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: AppColors.surface, border: Border.all(color: AppColors.line), borderRadius: BorderRadius.circular(18)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: l.holding != null
                ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(widget.holdingTitle ?? '', style: AppFonts.body(size: 15, weight: FontWeight.w600)),
                    if (widget.holdingSub != null) Text(widget.holdingSub!, style: AppFonts.body(size: 13, color: AppColors.meta)),
                  ])
                : Material(
                    color: AppColors.sunken,
                    borderRadius: BorderRadius.circular(14),
                    child: InkWell(
                      key: ValueKey('line:$i:material'),
                      borderRadius: BorderRadius.circular(14),
                      onTap: widget.onPickSpec,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              l.spec?.spec.label ?? '${context.t('goods_rec.material')} · ${context.t('goods_rec.pick')}',
                              style: l.spec == null ? AppFonts.body(size: 15, color: AppColors.meta) : AppFonts.body(size: 15, weight: FontWeight.w600),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
          ),
          if (widget.onRemove != null)
            IconButton(key: ValueKey('line:$i:remove'), tooltip: MaterialLocalizations.of(context).deleteButtonTooltip, onPressed: widget.onRemove, icon: const Icon(Icons.delete_outline_rounded, color: AppColors.meta)),
        ]),
        if (picked) ...[
          const SizedBox(height: 12),
          QtyUnitRow(keyPrefix: 'line:$i', qty: _qty, units: l.units, unit: l.unit, onQty: (v) => _set((l) => l.qty = v), onUnit: (u) => _set((l) => l.unit = u)),
          if (l.holding == null && widget.showLot) ...[
            const SizedBox(height: 12),
            TextField(key: ValueKey('line:$i:lot'), controller: _lot, onChanged: (v) => _set((l) => l.lot = v), decoration: InputDecoration(labelText: context.t('goods_rec.lot'), hintText: 'K-221')),
          ],
          if (l.holding == null && widget.showGrade) ...[
            const SizedBox(height: 12),
            FieldLabel(context.t('goods_rec.grade')),
            GradeRow(keyPrefix: 'line:$i:grade', grade: l.grade, onGrade: (g) => _set((l) => l.grade = g)),
          ],
          if (widget.theyLabel != null) ...[
            const SizedBox(height: 12),
            NumberField(key: ValueKey('line:$i:they'), controller: _they, label: widget.theyLabel, hint: l.unit, onChanged: (v) => _set((l) => l.theyFigure = v)),
            if (widget.theyHint != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(widget.theyHint!, style: AppFonts.body(size: 12.5, color: AppColors.meta))),
          ],
        ],
      ]),
    );
  }
}

/// Scrolls the widget under [key] into view after this frame: a form's message (short stock, an error) sits at the
/// end of a long form, under the fold, and must be seen after a failed save.
void revealAfterFrame(GlobalKey key) => WidgetsBinding.instance.addPostFrameCallback((_) {
      final c = key.currentContext;
      if (c != null && c.mounted) Scrollable.ensureVisible(c, duration: const Duration(milliseconds: 300), alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
    });
