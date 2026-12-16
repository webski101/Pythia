// The page's copy of Pythia's own text rules (src/lib/PythiaText.sol), so it can predict and check what the contract does.
import { Tok } from './vendor/tok.js'
import { MERGES } from './vendor/merges.js'

export const tok = new Tok(MERGES)
export const PREFIX = 'ask chatevm:'
const enc = new TextEncoder()
const dec = new TextDecoder()
const isSpace = (c: number) => c === 0x20 || c === 0x09 || c === 0x0a || c === 0x0d

/** Same as PythiaText.parse: "ask chatevm:" in any case after optional whitespace, then the trimmed rest. */
export function parsePrompt(name: string): string | null {
  const b = enc.encode(name)
  let s = 0, e = b.length
  while (s < e && isSpace(b[s])) s++
  if (e - s < 12) return null
  for (let i = 0; i < 12; i++) {
    let c = b[s + i]
    if (c >= 0x41 && c <= 0x5a) c |= 0x20
    if (c !== PREFIX.charCodeAt(i)) return null
  }
  s += 12
  while (s < e && isSpace(b[s])) s++
  while (e > s && isSpace(b[e - 1])) e--
  return s === e ? null : dec.decode(b.slice(s, e))
}

export function wordCount(p: string): number {
  return p.split(/[ \t\n\r]+/).filter(Boolean).length
}

/** Same as PythiaText.firstWords: the prompt up to the end of its n-th word. */
export function firstWords(p: string, n: number): string {
  const re = /[^ \t\n\r]+/g
  let m: RegExpExecArray | null, k = 0, end = p.length
  while ((m = re.exec(p))) { if (++k === n) { end = m.index + m[0].length; break } }
  return p.slice(0, end)
}

/** What Pythia will actually ask ChatEVM for this prompt (its retry ladder: whole, 6, 4, 2 words), or null if nothing fits. */
export function predictAsked(prompt: string): string | null {
  const words = wordCount(prompt)
  if (words <= 12 && enc.encode(prompt).length <= 160 && tok.fit(prompt).ok) return prompt
  for (const n of [6, 4, 2]) {
    if (n >= words) continue
    const p = firstWords(prompt, n)
    if (tok.fit(p).ok) return p
  }
  return null
}

/** Same as PythiaText.clean: control bytes -> ' ', bytes outside well-formed UTF-8 -> '?'. */
export function clean(b: Uint8Array): Uint8Array {
  const out = new Uint8Array(b.length)
  let i = 0
  while (i < b.length) {
    const c = b[i]
    if (c < 0x80) { out[i] = c < 0x20 || c === 0x7f ? 0x20 : c; i++; continue }
    const n = seqLen(b, i)
    if (n === 0) { out[i] = 0x3f; i++ } else { for (let k = 0; k < n; k++) out[i + k] = b[i + k]; i += n }
  }
  return out
}
function seqLen(b: Uint8Array, i: number): number {
  const c = b[i]
  let n = 0, lo = 0x80, hi = 0xbf
  if (c >= 0xc2 && c <= 0xdf) n = 2
  else if (c >= 0xe0 && c <= 0xef) { n = 3; if (c === 0xe0) lo = 0xa0; if (c === 0xed) hi = 0x9f }
  else if (c >= 0xf0 && c <= 0xf4) { n = 4; if (c === 0xf0) lo = 0x90; if (c === 0xf4) hi = 0x8f }
  else return 0
  if (i + n > b.length) return 0
  if (b[i + 1] < lo || b[i + 1] > hi) return 0
  for (let k = 2; k < n; k++) if (b[i + k] < 0x80 || b[i + k] > 0xbf) return 0
  return n
}

/** The claim name Pythia files for a raw ChatEVM reply. */
export function claimName(reply: Uint8Array): string {
  const c = clean(reply)
  return c.length === 0 ? '...' : dec.decode(c)
}

/** Read a Pythia claim description: "pythia v1 | asked: <p> | read: <r> | seed: 0x<64> | verify: ... | <link>". */
export function parseDesc(d: string): { asked: string; read: string; seed: `0x${string}` } | null {
  if (!d.startsWith('pythia v1 | asked: ')) return null
  const si = d.indexOf(' | seed: 0x')
  if (si < 0) return null
  const ri = d.lastIndexOf(' | read: ', si) // the read text never holds '|' (ChatEVM normalizes it away)
  if (ri < 0) return null
  const seed = d.slice(si + 9, si + 9 + 66)
  if (!/^0x[0-9a-f]{64}$/.test(seed)) return null
  return { asked: d.slice(19, ri), read: d.slice(ri + 9, si), seed: seed as `0x${string}` }
}

export const utf8 = (s: string) => enc.encode(s)
export const fromUtf8 = (b: Uint8Array) => dec.decode(b)
