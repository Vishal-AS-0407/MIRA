// Chat moderation, the same word list as shared/moderation.ts (which the server applies to every text sent through
// POST /api/chat/send). The composer checks first so a blocked text never leaves the phone and its bubble says
// why; a masked word goes out as the mask. test/moderation_test.dart fails if this list drifts from the shared one.

const String moderationMask = '***';

/// Whole message is blocked.
const List<String> blockWords = [
  'fuck',
  'fucking',
  'motherfucker',
  'bastard',
  'bitch',
  'asshole',
  'madarchod',
  'behenchod',
  'bhenchod',
  'chutiya',
  'bhosdike',
  'gaandu',
  'मादरचोद',
  'बहनचोद',
  'चूतिया',
  'भोसड़ीके',
  'गांडू',
  'thevidiya',
  'தேவடியா',
  'புண்டை',
  'zzblockprobe',
];

/// The word is masked, the rest of the message is delivered.
const List<String> maskWords = ['idiot', 'stupid', 'shit', 'harami', 'हरामी', 'kamina', 'कमीना', 'zzmaskprobe'];

enum ModerationAction { pass, mask, block }

// English (Latin) words match as whole words, ignoring case; other scripts match inside the text (as the server does).
RegExp _pattern(List<String> words) => RegExp(
      words.map((w) => RegExp(r'^[a-z]+$', caseSensitive: false).hasMatch(w) ? r'(?<![\p{L}\p{N}])' '${RegExp.escape(w)}' r'(?![\p{L}\p{N}])' : RegExp.escape(w)).join('|'),
      caseSensitive: false,
      unicode: true,
    );

final RegExp _block = _pattern(blockWords);
final RegExp _mask = _pattern(maskWords);

/// What moderation does to [text]: pass it, send it with words masked, or block it.
({ModerationAction action, String text}) moderateText(String text) {
  if (text.isEmpty) return (action: ModerationAction.pass, text: text);
  if (_block.hasMatch(text)) return (action: ModerationAction.block, text: '');
  final masked = text.replaceAll(_mask, moderationMask);
  return masked == text ? (action: ModerationAction.pass, text: text) : (action: ModerationAction.mask, text: masked);
}
