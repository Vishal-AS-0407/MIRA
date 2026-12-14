// Signed-in app shell: Home · Chats · Orders · Profile. Connects the chat engine on entry.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_services.dart';
import '../i18n/i18n.dart';
import 'goods_screen.dart';
import 'home_screen.dart';
import 'inbox_screen.dart';
import 'orders_screen.dart';
import 'profile_screen.dart';

class ShellScreen extends StatefulWidget {
  const ShellScreen({super.key});
  @override
  State<ShellScreen> createState() => _ShellScreenState();
}

/// Android only (MainActivity): sends the app to the background, like the Home button.
const _appChannel = MethodChannel('ai.mira/app');

class _ShellScreenState extends State<ShellScreen> with WidgetsBindingObserver {
  String _tab = 'home';
  final _visits = <String>{'home'};

  /// Goods shows only for businesses that have it (GET /api/sc/home answers; others get 404).
  bool _goods = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _boot());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Back in the foreground: the OS may have cut the chat's live stream meanwhile, so reopen it right away.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) AppServices.of(context).engine.resume();
  }

  Future<void> _boot() async {
    final services = AppServices.of(context);
    try {
      // Fresh language and trust from the server.
      await services.session.refreshMe();
      if (services.i18n.lang != services.session.language) await services.i18n.load(services.session.language);
    } catch (_) {/* offline: cached session still works */}
    unawaited(services.ensureChat().catchError((_) {}));
    // Calls: the web call layer signs in with the same session token (call/call_bridge.dart).
    final token = services.session.token;
    if (token != null && mounted) {
      services.calls.signIn(token);
      unawaited(services.pushes.start()); // ring this phone for calls while the app is closed (when configured)
    }
    try {
      await services.api.get('/api/sc/home');
      if (mounted) setState(() => _goods = true);
    } catch (_) {/* no Goods for this business */}
  }

  void _select(String id) => setState(() {
        _tab = id;
        _visits.add(id);
      });

  /// The bottom bar, in order: (id, icon, selected icon, label, page).
  List<(String, IconData, IconData, String, Widget Function())> _tabs(BuildContext context) => [
        ('home', Icons.home_outlined, Icons.home_rounded, context.t('nav.home'), () => HomeScreen(onOpenChats: () => _select('chats'))),
        ('chats', Icons.chat_bubble_outline_rounded, Icons.chat_bubble_rounded, context.t('nav.chats'), () => const InboxScreen()),
        if (_goods) ('goods', Icons.local_shipping_outlined, Icons.local_shipping_rounded, context.t('goods.title'), () => const GoodsScreen()),
        ('orders', Icons.inventory_2_outlined, Icons.inventory_2_rounded, context.t('nav.orders'), () => const OrdersScreen()),
        ('profile', Icons.person_outline_rounded, Icons.person_rounded, context.t('nav.profile'), () => const ProfileScreen()),
      ];

  @override
  Widget build(BuildContext context) {
    final tabs = _tabs(context);
    // Pages are built on first visit and then kept (IndexedStack).
    final pages = [for (final t in tabs) _visits.contains(t.$1) ? t.$5() : const SizedBox.shrink()];
    // Back on a tab goes to Home, and on Home sends the app to the background instead of closing it, as messaging
    // apps do (see MainActivity.kt).
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (AppServices.of(context).calls.onScreen) return; // the call screen is on top
        if (_tab != 'home') return _select('home');
        _appChannel.invokeMethod<void>('moveToBack').catchError((_) {});
      },
      child: _scaffold(context, tabs, pages),
    );
  }

  Widget _scaffold(BuildContext context, List<(String, IconData, IconData, String, Widget Function())> tabs, List<Widget> pages) {
    final index = tabs.indexWhere((t) => t.$1 == _tab).clamp(0, tabs.length - 1);
    return Scaffold(
      body: IndexedStack(index: index, children: pages),
      bottomNavigationBar: DecoratedBox(
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: Color(0xFFE7E9EC)))),
        child: NavigationBar(
          selectedIndex: index,
          onDestinationSelected: (i) => _select(tabs[i].$1),
          destinations: [
            for (final (id, icon, selected, label, _) in tabs)
              NavigationDestination(key: ValueKey('tab-$id'), icon: Icon(icon), selectedIcon: Icon(selected), label: label),
          ],
        ),
      ),
    );
  }
}
