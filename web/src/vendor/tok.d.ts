export interface Fit { ok: boolean; why: 'bytes' | 'word' | 'tokens' | null; bytes: number; tokens: number; longest: number }
export interface Window { sanitized: string; tokens: number; read: number; over: number; ok: boolean; why: Fit['why']; bytes: number; readText: string; ids: number[] }
export class Tok { constructor(merges: number[][]); fit(raw: string): Fit; window(raw: string): Window; encode(s: string): number[] }
export function sanitize(raw: string): string;
export const READ_BYTES: number, PROMPT_CAP: number, MAX_PRE: number;
