// Vendored from ChatEVM (https://chatevm.abxfs.app) under CC0-1.0. The onchain ChatEVM model uses the same
// byte-level sanitize + BPE pipeline (512-token vocabulary, 12-token / 160-byte prompt window, 24-symbol pre-token cap).
// Pythia (CC0): also adds one ES-module export line at the end so Vite can import it.
// Modified only by adding this attribution header. Original header follows.
//
// Browser/Node port of the NONCE input pipeline: byte-level sanitize -> BPE -> at most 12 tokens. Mirrors nonce/gen2.py (sanitize, Tok.encode, PROMPT_CAP) exactly;
// ui/test_tok.js checks it against Python vectors. The contract does the same thing on bytes, and it does not ignore input: a message of more than READ_BYTES bytes, a word of
// more than MAX_PRE symbols or more than 12 tokens makes the mint revert (TooLong). fit() answers exactly that question, so a page can refuse before the wallet opens.
const READ_BYTES = 160, PROMPT_CAP = 12, MAX_PRE = 24;
const CHARS = Array.from({ length: 95 }, (_, i) => String.fromCharCode(32 + i)).concat(['\n']); const C2I = new Map(CHARS.map((c, i) => [c, i + 1]));
const ALLOWED = new Set("abcdefghijklmnopqrstuvwxyz0123456789 .,?!'+*=:/-".split('').map(c => c.charCodeAt(0)));
function sanitize(raw) {
  const bytes = new TextEncoder().encode(raw).slice(0, READ_BYTES); let out = '', run = false;
  for (let c of bytes) {
    if (c >= 65 && c <= 90) c += 32; else if (c < 32 || c === 127) c = 32;
    if (ALLOWED.has(c)) { out += String.fromCharCode(c); run = false; } else if (!run) { out += '?'; run = true; }
  }
  return out.replace(/ +/g, ' ').replace(/^ +| +$/g, '');
}
const PRE = / ?[A-Za-z]+|[0-9]| ?[^A-Za-z0-9\s]+|\s+/g;           // same pre-tokenizer regex as Python (ASCII input only after sanitize)
class Tok {
  constructor(merges) {
    this.merges = merges; this.rank = new Map(merges.map(([a, b], k) => [a * 4096 + b, k])); this.vocab = new Map([...C2I].map(([c, i]) => [i, c]));
    merges.forEach(([a, b], k) => this.vocab.set(CHARS.length + 1 + k, this.vocab.get(a) + this.vocab.get(b))); this.V = CHARS.length + 1 + merges.length; this.cache = new Map();
  }
  piece(w) {
    if (this.cache.has(w)) return this.cache.get(w);
    const t = Array.from(w, c => C2I.get(c));
    while (t.length > 1) {
      let best = null;
      for (let i = 0; i < t.length - 1; i++) { const r = this.rank.get(t[i] * 4096 + t[i + 1]); if (r !== undefined && (best === null || r < best[0])) best = [r, i]; }
      if (best === null) break; t.splice(best[1], 2, CHARS.length + 1 + best[0]);
    }
    this.cache.set(w, t); return t;
  }
  encode(s) { const out = []; for (const w of s.match(PRE) || []) out.push(...this.piece(w.slice(0, MAX_PRE))); return out; }
  // does the message fit the window? bytes: raw UTF-8 bytes (max READ_BYTES); word: longest pre-token (max MAX_PRE symbols, a leading space counts); tokens: BPE tokens (max PROMPT_CAP).
  // The contract reverts TooLong() exactly when one of these is exceeded, so ok === false means the mint would revert.
  fit(raw) {
    const bytes = new TextEncoder().encode(raw).length, s = sanitize(raw); let tokens = 0, longest = 0;
    for (const w of s.match(PRE) || []) { longest = Math.max(longest, w.length); tokens += this.piece(w.slice(0, MAX_PRE)).length; }
    const why = bytes > READ_BYTES ? 'bytes' : longest > MAX_PRE ? 'word' : tokens > PROMPT_CAP ? 'tokens' : null;
    return { ok: !why, why, bytes, tokens, longest };
  }
  // what the oracle reads: the sanitized message as tokens, whether it fits, and by how much it does not (over = tokens beyond the twelfth)
  window(raw) {
    const s = sanitize(raw), ids = this.encode(s), read = ids.slice(0, PROMPT_CAP), f = this.fit(raw); let chars = 0;
    for (const i of read) chars += this.vocab.get(i).length;
    return { sanitized: s, tokens: ids.length, read: read.length, over: Math.max(0, ids.length - PROMPT_CAP), ok: f.ok, why: f.why, bytes: f.bytes, readText: s.slice(0, chars), ids: read };
  }
}
if (typeof module !== 'undefined') module.exports = { Tok, sanitize, READ_BYTES, PROMPT_CAP, MAX_PRE };
export { Tok, sanitize, READ_BYTES, PROMPT_CAP, MAX_PRE };
