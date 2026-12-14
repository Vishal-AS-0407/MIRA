// A call asks for the microphone twice in quick succession (as it rings, and again when the page answers and opens
// the microphone). The OS refuses a second request while the first is open (iOS: ERROR_ALREADY_REQUESTING_PERMISSIONS),
// which left an answered call stuck at "connecting". CallBridge now asks one request at a time.

import 'package:mira/call/call_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('SerialQueue runs tasks one after another, in order, and survives a failing task', () async {
    final q = SerialQueue();
    var running = 0, maxRunning = 0;
    final order = <int>[];
    Future<int> task(int i, {bool fail = false}) async {
      running++;
      maxRunning = running > maxRunning ? running : maxRunning;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      running--;
      order.add(i);
      if (fail) throw StateError('refused');
      return i;
    }

    final results = await Future.wait([
      q.run(() => task(1)),
      q.run(() => task(2, fail: true)).catchError((Object _) => -1),
      q.run(() => task(3)),
    ]);
    expect(maxRunning, 1);
    expect(order, [1, 2, 3]);
    expect(results, [1, -1, 3]);
  });

  test('CallBridge never has two permission requests open at once', () async {
    var open = 0, maxOpen = 0, asked = 0;
    final bridge = CallBridge(
      webBase: 'http://localhost',
      asker: ({required bool video}) async {
        asked++;
        open++;
        maxOpen = open > maxOpen ? open : maxOpen;
        await Future<void>.delayed(const Duration(milliseconds: 10));
        open--;
        return true;
      },
    );
    // The ring and the page's getUserMedia request arrive together.
    final granted = await Future.wait([bridge.ensurePermissions(video: false), bridge.ensurePermissions(video: false)]);
    expect(granted, [true, true]);
    expect(asked, 2);
    expect(maxOpen, 1);
  });
}
