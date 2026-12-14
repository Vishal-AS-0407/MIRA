// The phone's moderation list must stay identical to shared/moderation.ts (which the server applies to every
// text it is sent), and behave the same: whole-word Latin matches, in-text matches for other scripts.
import 'dart:io';

import 'package:mira/chat/moderation.dart';
import 'package:flutter_test/flutter_test.dart';

List<String> sharedList(String name) {
  final src = File('../shared/moderation.ts').readAsStringSync();
  final m = RegExp('export const $name = \\[([\\s\\S]*?)\\];').firstMatch(src);
  expect(m, isNotNull, reason: '$name not found in shared/moderation.ts');
  return RegExp(r"'([^']+)'").allMatches(m!.group(1)!).map((x) => x.group(1)!).toList();
}

void main() {
  test('word lists match shared/moderation.ts', () {
    expect(blockWords, sharedList('BLOCK_WORDS'));
    expect(maskWords, sharedList('MASK_WORDS'));
  });

  test('a block word stops the whole message', () {
    expect(moderateText('this is zzblockprobe really').action, ModerationAction.block);
    expect(moderateText('நீ புண்டை').action, ModerationAction.block);
  });

  test('a mask word is replaced, the rest goes through', () {
    final r = moderateText('Matrix check: zzmaskprobe, the last lot was late.');
    expect(r.action, ModerationAction.mask);
    expect(r.text, 'Matrix check: ***, the last lot was late.');
    expect(moderateText('Stupid delay').text, '*** delay');
  });

  test('Latin words match whole words only; clean text passes', () {
    expect(moderateText('Assessment of the shitake order').action, ModerationAction.pass);
    expect(moderateText('Please send 500 pcs by Friday').action, ModerationAction.pass);
  });
}
