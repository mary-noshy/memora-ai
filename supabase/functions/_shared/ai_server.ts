// Client for our own AI server (see ai-server/). It costs nothing per call and keeps audio off third-party services.
import type { Heard } from './groq.ts'

export type Spoken = 'mixed' | 'english' | 'auto'
export type Job = { status: 'queued' | 'running' | 'done' | 'failed'; progress: number
  result?: { duration: number; lines: (Heard & { speaker: number })[] } }
export type Ranking = { enough_evidence: boolean; min_score: number; results: { index: number; score: number }[] }

/** The server could not be reached or is overloaded. The work can wait or go elsewhere. */
export class Unreachable extends Error {}

export class AiServer {
  url: string
  key: string
  doFetch: typeof fetch
  constructor(url: string, key: string, doFetch: typeof fetch = fetch) {
    this.url = url.replace(/\/+$/, ''); this.key = key; this.doFetch = doFetch
  }

  async #call(method: string, path: string, body?: unknown, seconds = 20): Promise<Response> {
    let res: Response
    try {
      res = await this.doFetch(this.url + path, {
        method, signal: AbortSignal.timeout(seconds * 1000), redirect: 'error',
        headers: { authorization: `Bearer ${this.key}`, 'content-type': 'application/json' },
        ...(body !== undefined && { body: JSON.stringify(body) }),
      })
    } catch { throw new Unreachable('AI server did not answer') }
    // The tunnel answers 5xx, or 404 with a web page, when the PC behind it is off.
    const ours = res.status === 204 || (res.headers.get('content-type') ?? '').includes('json')
    if (res.status >= 500 || !ours) { await res.body?.cancel(); throw new Unreachable(`AI server unavailable (${res.status})`) }
    return res
  }
  async #json(method: string, path: string, body?: unknown, seconds?: number): Promise<any> {
    const res = await this.#call(method, path, body, seconds)
    if (!res.ok) throw new Error(`AI server refused ${path}: ${res.status}`)
    return await res.json()
  }

  start = async (urls: string[], spoken: Spoken): Promise<string> =>
    (await this.#json('POST', '/transcriptions/links', { urls, language: { mixed: 'ar', english: 'en', auto: '' }[spoken] })).id
  /** Null when the server no longer knows the job, for example after a restart. */
  async status(job: string): Promise<Job | null> {
    const res = await this.#call('GET', `/transcriptions/${encodeURIComponent(job)}`)
    if (res.status === 404) { await res.body?.cancel(); return null }
    if (!res.ok) throw new Error(`AI server refused a status check: ${res.status}`)
    return await res.json()
  }
  async forget(job: string): Promise<void> {
    await (await this.#call('DELETE', `/transcriptions/${encodeURIComponent(job)}`)).body?.cancel()
  }
  embed = async (texts: string[], kind: 'query' | 'passage'): Promise<string[]> =>
    (await this.#json('POST', '/embed', { texts, kind }, 40)).vectors.map((v: number[]) => JSON.stringify(v))
  rank = (question: string, passages: string[], top: number): Promise<Ranking> =>
    this.#json('POST', '/rank', { question, passages, top })
}
