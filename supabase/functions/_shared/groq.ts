// Groq: the backup for transcription and for writing. Our AI server and Cloudflare come first.
const BASE = 'https://api.groq.com/openai/v1'
// Each model has its own free quota, so a busy one falls through to the next.
// 20b is last: on a real Egyptian interview it often left out part of the answer; the other two did not.
export const CHAT_MODELS = ['openai/gpt-oss-120b', 'qwen/qwen3.8-27b', 'openai/gpt-oss-20b']
export const SPEECH_MODELS = ['whisper-large-v3', 'whisper-large-v3-turbo']

export class RateLimited extends Error {
  retryAfter: number
  constructor(retryAfter: number) { super('AI quota reached'); this.retryAfter = retryAfter }
}

async function firstAvailable(models: string[], key: string, path: string,
  body: (model: string) => { body: BodyInit; headers?: Record<string, string> }, doFetch: typeof fetch) {
  let wait = Infinity, failure = ''
  for (const model of models) {
    const { body: b, headers } = body(model)
    const res = await doFetch(BASE + path, {
      method: 'POST', body: b, signal: AbortSignal.timeout(60_000), headers: { authorization: `Bearer ${key}`, ...headers },
    })
    if (res.ok) return await res.json()
    const detail = (await res.text()).slice(0, 300)
    if (res.status === 429 || res.status >= 500) {
      wait = Math.min(wait, Number(res.headers.get('retry-after')) || 60)
      continue
    }
    failure = `AI provider error ${res.status}: ${detail}`
    // Too long for this model, or it wrote broken JSON: another model may manage.
    if (res.status === 413 || detail.includes('json_validate_failed')) continue
    throw new Error(failure)
  }
  if (wait === Infinity) throw new Error(failure)
  throw new RateLimited(Math.ceil(wait))
}

export async function chatJson(key: string, system: string, user: string, maxTokens = 2000,
  doFetch: typeof fetch = fetch, effort: 'low' | 'medium' = 'low'): Promise<Record<string, unknown>> {
  const out = await firstAvailable(CHAT_MODELS, key, '/chat/completions', (model) => ({
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({
      model, temperature: 0.1, max_completion_tokens: maxTokens, response_format: { type: 'json_object' },
      ...(model.startsWith('openai/') && { reasoning_effort: effort }),
      messages: [{ role: 'system', content: system }, { role: 'user', content: user }],
    }),
  }), doFetch)
  const parsed = JSON.parse(out.choices?.[0]?.message?.content ?? '')
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) throw new Error('AI returned malformed data')
  return parsed
}

// Shows the speech model the style to write in: Egyptian spelling, English words left in English.
export const EGYPTIAN_HINT = 'إحنا هنراجع الـ project دلوقتي، وبعدين نبعت الـ update للـ client عشان الـ deadline قرب.'

export type Heard = { start: number; end: number; text: string }

export async function transcribe(key: string, audio: Blob, filename: string,
  spoken: 'mixed' | 'english' | 'auto' = 'mixed', doFetch: typeof fetch = fetch): Promise<{ language: string | null; segments: Heard[] }> {
  const out = await firstAvailable(SPEECH_MODELS, key, '/audio/transcriptions', (model) => {
    const form = new FormData()
    form.append('file', audio, filename)
    form.append('model', model)
    form.append('response_format', 'verbose_json')
    form.append('temperature', '0')
    if (spoken === 'english') form.append('language', 'en')
    if (spoken === 'mixed') { form.append('language', 'ar'); form.append('prompt', EGYPTIAN_HINT) }
    return { body: form }
  }, doFetch)
  // Speech models invent phrases over silence. Drop segments the model itself flags as non-speech or looping.
  const segments = (out.segments ?? [])
    .filter((s: any) => !(s.no_speech_prob > 0.6 && s.avg_logprob < -0.7) && !(s.compression_ratio > 2.4))
    .map((s: any) => ({ start: s.start, end: s.end, text: String(s.text).trim() }))
    // Over silence the model can repeat the hint itself, which nobody said.
    .filter((s: Heard) => s.text && !(s.text.length > 12 && EGYPTIAN_HINT.includes(s.text)))
  return { language: out.language ?? null, segments }
}
