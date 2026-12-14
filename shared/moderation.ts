// Chat moderation word list, shared by the server and the web app.
// - The server checks every text sent through /api/chat/send: a BLOCK word stops the message (it is neither stored
//   nor delivered; the sender gets 422 {blocked: true}), a MASK word is replaced by MASK.
// - The web composer checks before sending, so the sender sees the notice at once.
// The two `zz…probe` words are for automated checks, so tests never need real abuse.

export const MASK = '***';

/** Whole message is blocked. Clear abuse and slurs in English, Hindi (both scripts) and Tamil (both scripts). */
export const BLOCK_WORDS = [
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

/** Milder insults: the word is masked, the rest of the message is delivered. */
export const MASK_WORDS = ['idiot', 'stupid', 'shit', 'harami', 'हरामी', 'kamina', 'कमीना', 'zzmaskprobe'];

export type ModerationAction = 'pass' | 'mask' | 'block';

const esc = (s: string) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
// English (Latin) words match as whole words, ignoring case; other scripts match inside the text.
const pattern = (words: string[]) => words.map((w) => (/^[a-z]+$/i.test(w) ? `(?<![\\p{L}\\p{N}])${esc(w)}(?![\\p{L}\\p{N}])` : esc(w))).join('|');
const blockRe = new RegExp(pattern(BLOCK_WORDS), 'iu');
const maskRe = new RegExp(pattern(MASK_WORDS), 'giu');

/** Moderation verdict for one text. */
export function moderateText(text: string): { action: ModerationAction; text: string } {
  if (!text) return { action: 'pass', text };
  if (blockRe.test(text)) return { action: 'block', text: '' };
  const masked = text.replace(maskRe, MASK);
  return masked === text ? { action: 'pass', text } : { action: 'mask', text: masked };
}
