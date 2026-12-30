// Writing summaries and answers. Cloudflare first (free daily allowance, reads a whole meeting in one call), then Groq.
import { chatJson, RateLimited } from './groq.ts'

export type Llm = { cloudflare: { account: string; token: string } | null; groq: string | null }
export const CLOUDFLARE_MODEL = '@cf/google/gemma-4-26b-a4b-it'

/** Gemma sometimes writes "called "fancy" by" without escaping the inner quotes. A quote mark ends a string only where JSON could go on. */
function escapeInnerQuotes(t: string): string {
  let out = '', inside = false
  const open: string[] = []
  for (let i = 0; i < t.length; i++) {
    const c = t[i]
    if (!inside) {
      if (c === '{' || c === '[') open.push(c)
      else if (c === '}' || c === ']') open.pop()
      else if (c === '"') inside = true
      out += c
    } else if (c === '\\') out += c + (t[++i] ?? '')
    else if (c === '\n') out += '\\n'
    else if (c !== '"') out += c
    else {
      const rest = t.slice(i + 1, i + 80)
      inside = !(/^\s*([:}\]]|$)/.test(rest) || (open.at(-1) === '[' ? /^\s*,\s*"/ : /^\s*,\s*"\w+"\s*:/).test(rest))
      out += inside ? '\\"' : c
    }
  }
  return out
}

/** The first {...} in a reply, ignoring code fences and thinking text around it. */
export function readJson(text: unknown): Record<string, unknown> {
  const t = String(text ?? '').replace(/<think>[\s\S]*?<\/think>/g, '')
  const body = t.slice(t.indexOf('{'), t.lastIndexOf('}') + 1)
  let parsed
  try { parsed = JSON.parse(body) } catch { parsed = JSON.parse(escapeInnerQuotes(body)) }
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) throw new Error('AI returned malformed data')
  return parsed
}

export async function cloudflareJson(cf: NonNullable<Llm['cloudflare']>, system: string, user: string, maxTokens: number,
  seconds = 40, doFetch: typeof fetch = fetch): Promise<Record<string, unknown>> {
  const res = await doFetch(`https://api.cloudflare.com/client/v4/accounts/${cf.account}/ai/v1/chat/completions`, {
    method: 'POST', signal: AbortSignal.timeout(seconds * 1000),
    headers: { authorization: `Bearer ${cf.token}`, 'content-type': 'application/json' },
    body: JSON.stringify({
      model: CLOUDFLARE_MODEL, temperature: 0.1, max_completion_tokens: maxTokens,
      // No response_format: tested 30 Dec 2026, JSON mode made Gemma run on until it was cut off.
      chat_template_kwargs: { enable_thinking: false },
      messages: [{ role: 'system', content: system }, { role: 'user', content: user }],
    }),
  })
  if (!res.ok) {
    const detail = (await res.text()).slice(0, 300)
    // 3036: today's free allowance is used up. Other 429s are short.
    if (res.status === 429) throw new RateLimited(detail.includes('3036') ? 1800 : 60)
    throw new Error(`Cloudflare error ${res.status}: ${detail}`)
  }
  const choice = (await res.json()).choices?.[0]
  if (choice?.finish_reason === 'length') throw new Error('AI reply was cut off')
  return readJson(choice?.message?.content)
}

export async function askAi(llm: Llm, system: string, user: string, maxTokens = 2000,
  doFetch: typeof fetch = fetch, effort: 'low' | 'medium' = 'low'): Promise<Record<string, unknown>> {
  let first: unknown = new Error('No AI provider is set up')
  if (llm.cloudflare) {
    try { return await cloudflareJson(llm.cloudflare, system, user, maxTokens, 40, doFetch) }
    catch (e) { first = e; console.error('cloudflare failed', e instanceof Error ? e.message : 'unknown') }
  }
  if (!llm.groq) throw first
  try { return await chatJson(llm.groq, system, user, maxTokens, doFetch, effort) }
  catch (e) {
    if (e instanceof RateLimited && first instanceof RateLimited) throw new RateLimited(Math.min(e.retryAfter, first.retryAfter))
    throw e
  }
}
