// Nothing the model says is trusted until it is tied to a real transcript line.
export type Line = { idx: number; text: string; speaker?: number | null }

const words = (t: string): string[] =>
  t.toLowerCase().normalize('NFKC').replace(/[\u064B-\u0652\u0640]/g, '')
    .replace(/[أإآ]/g, 'ا').replace(/ى/g, 'ي').replace(/ة/g, 'ه')
    .replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x0660))
    .match(/[\p{L}\p{N}]+/gu) ?? []

/** True when the quote's words really occur, in order, in the source text (small slips allowed). */
export function quoteMatches(quote: string, source: string): boolean {
  const q = words(quote), s = words(source)
  if (q.length === 0) return false
  let at = 0, hits = 0
  for (const w of q) {
    const found = s.indexOf(w, at)
    if (found >= 0) { hits++; at = found + 1 }
    else if (/\p{N}/u.test(w)) return false // a wrong number is never a small slip
  }
  return hits / q.length >= 0.8
}

/** Line a quote belongs to: the cited one, or a direct neighbour when speech was split. */
export function groundedIdx(lines: Line[], idx: unknown, quote: unknown): number | null {
  if (!Number.isInteger(idx) || typeof quote !== 'string') return null
  const at = lines.findIndex((l) => l.idx === idx)
  if (at < 0) return null
  if (quoteMatches(quote, lines[at].text)) return lines[at].idx
  const near = lines.slice(Math.max(0, at - 1), at + 2)
  return quoteMatches(quote, near.map((l) => l.text).join(' ')) ? lines[at].idx : null
}
