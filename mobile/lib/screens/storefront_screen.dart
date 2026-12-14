// A business's storefront as other traders see it (GET /api/businesses/:id): who they are, trust and badges, what
// they make, their products with price / MOQ / stock / dispatch, and reviews. "Chat with seller" or a product's
// "Ask about this product" opens (or creates) the deal chat. Mirrors web/src/screens/Storefront.tsx (viewer side).
import 'package:material_ui/material_ui.dart';

import '../api/json.dart';
import '../app_services.dart';
import '../cards/format.dart';
import '../i18n/i18n.dart';
import '../i18n/languages.dart';
import '../theme/tokens.dart';
import '../widgets/ui.dart';
import 'nav.dart';

Future<void> openStorefront(BuildContext context, String businessId) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => StorefrontScreen(businessId: businessId)));

class StorefrontScreen extends StatefulWidget {
  const StorefrontScreen({super.key, required this.businessId});
  final String businessId;
  @override
  State<StorefrontScreen> createState() => _StorefrontScreenState();
}

class _StorefrontScreenState extends State<StorefrontScreen> {
  Map<String, dynamic>? _data;
  Object? _error;
  bool _aboutOpen = false;
  String? _opening; // listing id ('' = the seller) while the deal chat opens

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final d = asMap(await AppServices.of(context).api.get('/api/businesses/${Uri.encodeComponent(widget.businessId)}'));
      if (mounted) setState(() => _data = d);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _chat({String? listingId}) async {
    setState(() => _opening = listingId ?? '');
    try {
      await openDealWith(context, widget.businessId, listingId: listingId);
    } catch (e) {
      if (mounted) showToast(context, errorText(context, e));
    } finally {
      if (mounted) setState(() => _opening = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _data;
    final b = asMap(d?['business']);
    final mine = b['id'] != null && b['id'] == AppServices.of(context).session.user?.businessId;
    return Scaffold(
      appBar: AppBar(title: Text(asStr(b['name']), maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: d == null
          ? (_error != null
              ? EmptyState(title: errorText(context, _error), action: context.t('storefront.retry'), onAction: _load, icon: Icons.cloud_off_rounded)
              : const Center(child: CircularProgressIndicator()))
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: EdgeInsets.fromLTRB(16, 8, 16, 24 + MediaQuery.paddingOf(context).bottom),
                children: [
                  _header(context, b),
                  const SizedBox(height: 12),
                  _trust(context, b),
                  if (asStr(b['about']).isNotEmpty) ...[const SizedBox(height: 12), _about(context, asStr(b['about']))],
                  const SizedBox(height: 20),
                  SectionTitle(context.t('storefront.products')),
                  const SizedBox(height: 8),
                  ..._products(context, asMapList(d['listings']), mine),
                  if (asMapList(d['reviews']).isNotEmpty) ...[
                    const SizedBox(height: 20),
                    SectionTitle(context.t('storefront.reviews')),
                    const SizedBox(height: 8),
                    for (final r in asMapList(d['reviews']).take(10)) _Review(review: r),
                  ],
                ],
              ),
            ),
      bottomNavigationBar: d == null || mine
          ? null
          : SafeArea(
              minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: PillButton(
                key: const ValueKey('store-chat'),
                label: context.t('storefront.chat_seller'),
                icon: Icons.chat_bubble_rounded,
                large: true,
                expand: true,
                loading: _opening == '',
                onPressed: _opening != null ? null : () => _chat(),
              ),
            ),
    );
  }

  Widget _header(BuildContext context, Map<String, dynamic> b) {
    final facts = [asStr(b['role']), [asStr(b['area']), asStr(b['city'])].where((x) => x.isNotEmpty).join(', '), langNative(asStrOrNull(b['language']))].where((x) => x.isNotEmpty).join(' · ');
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      InitialsAvatar(name: asStr(b['name']), accent: asStrOrNull(b['accent']), size: 56),
      const SizedBox(width: 12),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(asStr(b['name']), style: AppFonts.head(size: 20, weight: FontWeight.w700)),
          if (asStr(b['ownerName']).isNotEmpty) Text(asStr(b['ownerName']), style: AppFonts.body(size: 14, color: AppColors.ink2)),
          if (facts.isNotEmpty) Text(facts, style: AppFonts.body(size: 13, color: AppColors.meta)),
          if (asInt(b['replyMinutes']) > 0)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(children: [
                const Icon(Icons.bolt_rounded, size: 15, color: AppColors.success),
                const SizedBox(width: 3),
                Text(context.t('storefront.replies_in', {'n': asInt(b['replyMinutes'])}), style: AppFonts.body(size: 13, color: AppColors.success, weight: FontWeight.w600)),
              ]),
            ),
        ]),
      ),
    ]);
  }

  Widget _trust(BuildContext context, Map<String, dynamic> b) {
    final trust = asMap(b['trust']);
    final score = asIntOrNull(trust['score']);
    final rating = asNumOrNull(trust['ratingAvg']);
    final badges = <(IconData, String)>[
      if (b['gstVerified'] == true) (Icons.verified_rounded, context.t('storefront.gst')),
      if (b['isManufacturer'] == true) (Icons.factory_rounded, context.t('storefront.mfr')),
      if (b['unitVisited'] == true) (Icons.where_to_vote_rounded, context.t('storefront.visited')),
    ];
    return Surface(
      radius: AppRadius.lg,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          if (score != null) ScoreRing(score: score, size: 60),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(context.t('storefront.trust_title'), style: AppFonts.head(size: 16, weight: FontWeight.w600)),
              if (rating != null)
                Text('★ $rating ${context.t('storefront.ratings_n', {'n': asInt(trust['ratingCount'])})}', style: AppFonts.body(size: 14, color: AppColors.ink2))
              else if (trust['isNew'] == true)
                Text(context.t('storefront.trust_new'), style: AppFonts.body(size: 13, color: AppColors.meta)),
            ]),
          ),
        ]),
        if (badges.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final (icon, label) in badges) StatusPill(label: label, tone: Tone.success, icon: icon),
          ]),
        ],
        if (asStrList(b['sells']).isNotEmpty || asStr(b['capacity']).isNotEmpty) ...[
          const SizedBox(height: 10),
          if (asStrList(b['sells']).isNotEmpty) Text(asStrList(b['sells']).map(context.category).join(' · '), style: AppFonts.body(size: 13.5, color: AppColors.ink2)),
          if (asStr(b['capacity']).isNotEmpty) Text('${context.t('storefront.capacity_day')}: ${asStr(b['capacity'])}', style: AppFonts.body(size: 13, color: AppColors.meta)),
        ],
      ]),
    );
  }

  Widget _about(BuildContext context, String about) => Surface(
        radius: AppRadius.lg,
        onTap: about.length > 160 ? () => setState(() => _aboutOpen = !_aboutOpen) : null,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(context.t('storefront.about'), style: AppFonts.head(size: 15, weight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text(about, maxLines: _aboutOpen ? null : 4, overflow: _aboutOpen ? null : TextOverflow.ellipsis, style: AppFonts.body(size: 14, color: AppColors.ink2)),
          if (about.length > 160)
            Text(context.t(_aboutOpen ? 'storefront.less' : 'storefront.more'), style: AppFonts.body(size: 13, weight: FontWeight.w600, color: AppColors.primary)),
        ]),
      );

  List<Widget> _products(BuildContext context, List<Map<String, dynamic>> listings, bool mine) {
    final active = listings.where((l) => l['active'] != false).toList();
    if (active.isEmpty) return [Text(context.t('storefront.no_products'), style: AppFonts.body(color: AppColors.meta))];
    return [
      for (final l in active)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _ProductRow(
            listing: l,
            opening: _opening == asStr(l['id']),
            onEnquire: mine || _opening != null ? null : () => _chat(listingId: asStr(l['id'])),
          ),
        ),
    ];
  }
}

class _ProductRow extends StatelessWidget {
  const _ProductRow({required this.listing, required this.opening, this.onEnquire});
  final Map<String, dynamic> listing;
  final bool opening;
  final VoidCallback? onEnquire;

  @override
  Widget build(BuildContext context) {
    final l = listing;
    final art = asMap(l['art']);
    final unit = asStr(l['unit'], 'piece');
    final unitShort = context.t('storefront.${switch (unit) { 'kg' => 'kg', 'dozen' => 'dozen', _ => 'pc' }}');
    final stock = asInt(l['stock']);
    final facts = [
      if (asInt(l['moq']) > 0) context.t('storefront.moq', {'n': asInt(l['moq'])}),
      stock > 0 ? context.t('storefront.ready', {'n': stock}) : context.t('storefront.made_to_order'),
      if (asInt(l['leadDays']) > 0) '${context.t('storefront.dispatch')} ${context.t('storefront.n_days', {'n': asInt(l['leadDays'])})}',
    ].join(' · ');
    return Surface(
      radius: AppRadius.lg,
      padding: const EdgeInsets.all(12),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        GarmentThumb(shape: asStrOrNull(art['shape']), color: asStrOrNull(art['color']), size: 56),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(asStr(l['title']), maxLines: 2, overflow: TextOverflow.ellipsis, style: AppFonts.body(size: 15, weight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text.rich(TextSpan(children: [
              TextSpan(text: inr(asNumOrNull(l['price'])), style: AppFonts.money(size: 17)),
              TextSpan(text: context.t('storefront.per', {'u': unitShort}), style: AppFonts.body(size: 13, color: AppColors.meta)),
            ])),
            Text(facts, style: AppFonts.body(size: 12.5, color: AppColors.meta)),
            if (onEnquire != null || opening) ...[
              const SizedBox(height: 8),
              PillButton(key: ValueKey('enquire:${l['id']}'), label: context.t('storefront.enquire'), variant: PillVariant.tint, small: true, loading: opening, onPressed: onEnquire),
            ],
          ]),
        ),
      ]),
    );
  }
}

class _Review extends StatelessWidget {
  const _Review({required this.review});
  final Map<String, dynamic> review;
  @override
  Widget build(BuildContext context) {
    final scores = asMap(review['scores']).values.map(asNumOrNull).whereType<num>().toList();
    final avg = scores.isEmpty ? null : scores.reduce((a, b) => a + b) / scores.length;
    final rater = asMap(review['rater']);
    final comment = asStr(review['comment']);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Surface(
        radius: AppRadius.md,
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(asStr(rater['name'], context.t('storefront.buyer')), style: AppFonts.body(size: 14, weight: FontWeight.w600))),
            if (avg != null) Text('★ ${avg.toStringAsFixed(1)}', style: AppFonts.body(size: 14, weight: FontWeight.w700, color: AppColors.accentInk)),
          ]),
          if (comment.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(comment, style: AppFonts.body(size: 14, color: AppColors.ink2))),
        ]),
      ),
    );
  }
}
