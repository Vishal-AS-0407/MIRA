// node mobile/tool/port_strings.mjs <web source file> <web namespace> <mobile namespace> key[=mobileKey] ...
// (paths from the repo root, e.g. web/src/screens/goods/Record.strings.ts goods_record goods_rec save undo)
// Copies web strings (en/ta/hi inline tables + te/kn/ml/bn/or/mr/gu overlay JSON) into mobile/assets/i18n/<lang>.json.
import fs from 'node:fs';
import { fileURLToPath } from 'node:url';
const ROOT = fileURLToPath(new URL('../..', import.meta.url)).replace(/\/$/, '');
const [file, webNs, mobNs, ...keys] = process.argv.slice(2);
const src = fs.readFileSync(`${ROOT}/${file}`, 'utf8');
function table(lang) {
  const m = new RegExp(`const ${lang}(?:\\s*:\\s*[A-Za-z<>, ]+)?\\s*=\\s*\\{`).exec(src);
  if (!m) return {};
  let i = src.indexOf('{', m.index), d = 0, j = i;
  for (; j < src.length; j++) { if (src[j] === '{') d++; else if (src[j] === '}' && !--d) break; }
  return Function('return ' + src.slice(i, j + 1).replace(/\s+as\s+const/g, ''))();
}
let inline = { en: table('en'), ta: table('ta'), hi: table('hi') };
if (!Object.keys(inline.en).length) {
  // defineStrings('ns', { en: {...}, ta: {...}, hi: {...} }) form
  const at = src.indexOf('defineStrings(');
  let i = src.indexOf('{', at), d = 0, j = i;
  for (; j < src.length; j++) { if (src[j] === '{') d++; else if (src[j] === '}' && !--d) break; }
  const all = Function('return ' + src.slice(i, j + 1))();
  inline = { en: all.en ?? {}, ...(all.ta ? { ta: all.ta } : {}), ...(all.hi ? { hi: all.hi } : {}) };
  for (const l of ['te', 'kn', 'ml', 'bn', 'or', 'mr', 'gu']) if (all[l]) inline[l] = all[l];
}
const LANGS = ['en', 'ta', 'hi', 'te', 'kn', 'ml', 'bn', 'or', 'mr', 'gu'];
for (const lang of LANGS) {
  const overlay = inline[lang] ? null : JSON.parse(fs.readFileSync(`${ROOT}/web/src/locales/${lang}.json`, 'utf8'))[webNs] ?? {};
  const out = `${ROOT}/mobile/assets/i18n/${lang}.json`;
  const j = JSON.parse(fs.readFileSync(out, 'utf8'));
  j[mobNs] ??= {};
  for (const spec of keys) {
    const [k, mk = k] = spec.split('=');
    const v = (inline[lang] ?? overlay)[k] ?? inline.en[k];
    if (v == null) throw new Error(`missing ${k} (${lang})`);
    j[mobNs][mk] = v;
  }
  fs.writeFileSync(out, JSON.stringify(j, null, 2) + '\n');
}
console.log('ported', keys.length, 'keys into', mobNs, 'for', LANGS.length, 'languages; e.g. ta:', JSON.parse(fs.readFileSync(`${ROOT}/mobile/assets/i18n/ta.json`, 'utf8'))[mobNs][keys[0].split('=').pop()]);
