// Which supplier wins each compare row.
import 'package:mira/screens/compare_screen.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('lowest wins for price-like rows, highest for trust-like rows', () {
    expect(bestColumns([92, 98, 149], Better.min), {0});
    expect(bestColumns([85, 74, 93], Better.max), {2});
  });

  test('ties share the win; all equal or too few values means no winner', () {
    expect(bestColumns([1, 1, 3], Better.min), {0, 1});
    expect(bestColumns([5, 5], Better.max), isEmpty);
    expect(bestColumns([null, 4.5, null], Better.max), isEmpty);
    expect(bestColumns([null, 4.5, 4.8], Better.max), {2});
  });

  test('yes/no rows mark the yeses unless everyone has it', () {
    expect(bestColumns([true, false, true], Better.yes), {0, 2});
    expect(bestColumns([true, true], Better.yes), isEmpty);
    expect(bestColumns([false, false], Better.yes), isEmpty);
  });
}
