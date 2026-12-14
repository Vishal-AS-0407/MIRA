// Receiver-side translation. The server does the work (POST /api/translate: Sarvam AI's translation model for
// Indian languages, with the LLM as a fallback), and every answer must keep the source's numbers, ₹ amounts and sizes.
// Results are cached by (id, text, language) in localStorage.
import { api } from '../lib/api';
import { hash } from '../lib/format';

export interface TranslateRequest {
  /** Message id (or any stable id for free text). */
  id: string;
  text: string;
  /** Source language if known; 'auto' or undefined lets the service detect it. */
  from?: string;
  /** Kept for callers; both kinds are translated the same way. */
  kind?: 'message' | 'text';
}

/** True when every number / ₹ amount / size token of the source appears in the translation. */
export function numbersKept(source: string, translated: string): boolean {
  // Native digits count as the same number (a translator may write "১২,০০০" for 12,000 in Bengali, "१२" in Hindi…).
  const ascii = (t: string) => t.replace(/\p{Nd}/gu, nativeDigit);
  const nums = (t: string) => (ascii(t).match(/\d[\d,]*(?:\.\d+)?/g) ?? []).map((n) => n.replace(/,/g, '')).sort();
  const a = nums(source);
  const b = nums(translated);
  if (a.length !== b.length || a.some((n, i) => n !== b[i])) return false;
  const sizes = (t: string) => (t.match(/\b(?:XXXL|XXL|XL|XS|[2-5]XL)\b/gi) ?? []).map((x) => x.toUpperCase()).sort().join(',');
  return sizes(source) === sizes(translated);
}

// Digit zero of the scripts a translation may use (Arabic-Indic, Devanagari, Bengali, Gurmukhi, Gujarati, Odia,
// Tamil, Telugu, Kannada, Malayalam). Each script's ten digits are contiguous from its zero.
const DIGIT_ZEROS = [0x660, 0x6f0, 0x966, 0x9e6, 0xa66, 0xae6, 0xb66, 0xbe6, 0xc66, 0xce6, 0xd66];
function nativeDigit(d: string): string {
  const cp = d.codePointAt(0) ?? 48;
  const zero = DIGIT_ZEROS.find((z) => cp >= z && cp <= z + 9);
  return zero == null ? d : String(cp - zero);
}

// ── Cache ──────────────────────────────────────────────────────────────────
// v3: earlier caches hold translations from other engines; drop them.
const CACHE_KEY = 'cc_tr_v3';
const OLD_CACHE_KEYS = ['cc_tr_v1', 'cc_tr_v2'];
const CACHE_MAX = 800;
const cache = new Map<string, string>();
let cacheLoaded = false;
let saveTimer: ReturnType<typeof setTimeout> | null = null;

const cacheKey = (r: TranslateRequest, to: string) => `${to}|${r.id}|${hash(r.text).toString(36)}`;

function loadCache() {
  if (cacheLoaded) return;
  cacheLoaded = true;
  try {
    for (const k of OLD_CACHE_KEYS) localStorage.removeItem(k);
    const raw = localStorage.getItem(CACHE_KEY);
    if (raw) for (const [k, v] of JSON.parse(raw) as [string, string][]) cache.set(k, v);
  } catch {
    /* ignore */
  }
}

function remember(key: string, text: string) {
  cache.delete(key);
  cache.set(key, text);
  while (cache.size > CACHE_MAX) cache.delete(cache.keys().next().value as string);
  if (saveTimer) return;
  saveTimer = setTimeout(() => {
    saveTimer = null;
    try {
      localStorage.setItem(CACHE_KEY, JSON.stringify([...cache.entries()]));
    } catch {
      /* quota: keep memory cache only */
    }
  }, 800);
}

export function cachedTranslation(r: TranslateRequest, to: string): string | undefined {
  loadCache();
  return cache.get(cacheKey(r, to));
}

// ── Server ─────────────────────────────────────────────────────────────────
async function viaServer(reqs: TranslateRequest[], to: string): Promise<Map<string, string>> {
  const out = new Map<string, string>();
  if (!reqs.length) return out;
  // Pass a source language only when the text is written in that script: Latin text from a Telugu speaker is
  // usually English (or Tenglish), and telling the server "from Telugu" made it hand the text back unchanged.
  const froms = new Set(reqs.map((r) => (r.from && r.from !== 'auto' && scriptLang(r.text, r.from) === r.from ? r.from : 'auto')));
  try {
    const r = await api.post<{ translations?: (string | null)[] }>('/api/translate', {
      texts: reqs.map((x) => x.text),
      to,
      ...(froms.size === 1 && !froms.has('auto') ? { from: [...froms][0] } : {}),
    });
    (r?.translations ?? []).forEach((t, i) => {
      if (typeof t === 'string' && t.trim() && isDifferent(t, reqs[i].text)) out.set(reqs[i].id, t);
    });
  } catch {
    /* translation is best effort; the original stays visible */
  }
  return out;
}

// ── Entry point ────────────────────────────────────────────────────────────
const inflight = new Map<string, Promise<string | null>>();

/** Translates items into `to`. The map holds only successful translations. */
export async function translateItems(items: TranslateRequest[], to: string): Promise<Map<string, string>> {
  loadCache();
  const out = new Map<string, string>();
  const todo: TranslateRequest[] = [];
  const waits: Promise<void>[] = [];

  for (const it of items) {
    if (!it.text?.trim() || (it.from && it.from === to)) continue;
    const key = cacheKey(it, to);
    const hit = cache.get(key);
    if (hit !== undefined) {
      out.set(it.id, hit);
      continue;
    }
    const running = inflight.get(key);
    if (running) {
      waits.push(running.then((t) => void (t != null && out.set(it.id, t))));
      continue;
    }
    todo.push(it);
  }

  if (todo.length) {
    const run = (async () => {
      const result = new Map<string, string>();
      (await viaServer(todo, to)).forEach((v, k) => {
        const req = todo.find((r) => r.id === k);
        // A translation that changed a number or a size is worse than no translation in a trade chat.
        if (req && numbersKept(req.text, v)) result.set(k, v);
      });
      for (const req of todo) {
        const t = result.get(req.id);
        // An unchanged "translation" may be a silent service failure: don't pin it in the cache.
        if (t != null && isDifferent(t, req.text)) remember(cacheKey(req, to), t);
      }
      return result;
    })();

    todo.forEach((req) => {
      const key = cacheKey(req, to);
      const p = run.then((m) => m.get(req.id) ?? null).finally(() => inflight.delete(key));
      inflight.set(key, p);
    });
    const result = await run;
    result.forEach((v, k) => out.set(k, v));
  }

  await Promise.all(waits);
  return out;
}

const SCRIPTS: [RegExp, string][] = [
  [/[஀-௿]/g, 'ta'],
  [/[ऀ-ॿ]/g, 'hi'],
  [/[ఀ-౿]/g, 'te'],
  [/[ಀ-೿]/g, 'kn'],
  [/[ഀ-ൿ]/g, 'ml'],
  [/[ঀ-৿]/g, 'bn'],
  [/[଀-୿]/g, 'or'],
  [/[઀-૿]/g, 'gu'],
];

/**
 * The language a message is written in, from its script (Tamil script → 'ta', Devanagari → 'hi', …);
 * `hint` breaks the Devanagari tie for Marathi. Latin-script text (English, Hinglish, Tanglish) → null.
 */
export function scriptLang(text: string, hint?: string | null): string | null {
  let best: string | null = null;
  let most = 0;
  for (const [re, lang] of SCRIPTS) {
    const n = text.match(re)?.length ?? 0;
    if (n > most) {
      most = n;
      best = lang;
    }
  }
  if (!best) return null;
  return best === 'hi' && hint === 'mr' ? 'mr' : best;
}

/** True when the translation differs meaningfully from the source (avoid "Translated" labels on same-language text). */
export function isDifferent(a: string, b: string) {
  const norm = (s: string) => s.toLowerCase().replace(/[\s\p{P}]+/gu, '');
  return norm(a) !== norm(b);
}
