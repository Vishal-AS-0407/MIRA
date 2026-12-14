// Hosts the call WebView above every screen (MaterialApp.builder). While no call is on, the WebView is kept
// alive as a transparent 1×1 view that ignores touches, so the page stays connected and incoming calls ring;
// during a call it covers the whole app with the web call screen. Back presses still reach the screen underneath,
// so ShellScreen and DealScreen ignore Back while [CallBridge.onScreen].
import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'call_bridge.dart';

class CallLayer extends StatelessWidget {
  const CallLayer({super.key, required this.bridge, required this.child});
  final CallBridge bridge;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: bridge,
        builder: (context, _) {
          final c = bridge.controller;
          final show = bridge.onScreen;
          return Stack(children: [
            child,
            if (c != null && bridge.signedIn)
              show
                  ? Positioned.fill(child: _view(c, true))
                  : Positioned(left: 0, top: 0, width: 1, height: 1, child: _view(c, false)),
          ]);
        },
      );

  Widget _view(WebViewController c, bool show) => IgnorePointer(
        ignoring: !show,
        child: Opacity(
          opacity: show ? 1 : 0,
          child: WebViewWidget(key: const ValueKey('cc-call-webview'), controller: c),
        ),
      );
}
