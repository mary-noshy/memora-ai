// Sends a recording to our AI server and collects the transcript on later runs.
import { type AiServer, type Job, type Spoken, Unreachable } from './ai_server.ts'

export type JobRow = { job_id: string | null; failures: number; down_since: string | null }
export type Step =
  | { next: 'wait'; seconds: number; progress?: number }
  | { next: 'save'; result: NonNullable<Job['result']>; job: string }
  | { next: 'backup' } // give this recording to the backup service

const MAX_FAILURES = 3
const PATIENCE_MS = 5 * 60_000 // a PC restart should not send audio to an outside service

export async function speechStep(ai: AiServer, row: JobRow | null, links: () => Promise<string[]>, spoken: Spoken,
  save: (row: JobRow) => Promise<void>, hasBackup: boolean, now = Date.now()): Promise<Step> {
  const r = row ?? { job_id: null, failures: 0, down_since: null }
  if (r.failures >= MAX_FAILURES) {
    if (hasBackup) return { next: 'backup' }
    throw new Error('AI server could not transcribe this recording')
  }
  try {
    if (!r.job_id) {
      await save({ ...r, down_since: null, job_id: await ai.start(await links(), spoken) })
      return { next: 'wait', seconds: 10, progress: 0 }
    }
    const job = await ai.status(r.job_id)
    if (job?.status === 'done' && job.result) return { next: 'save', result: job.result, job: r.job_id }
    if (!job || job.status === 'failed') {
      await save({ job_id: null, failures: r.failures + 1, down_since: null })
      return { next: 'wait', seconds: 5, progress: 0 }
    }
    if (r.down_since) await save({ ...r, down_since: null })
    return { next: 'wait', seconds: 20, progress: job.progress }
  } catch (e) {
    if (!(e instanceof Unreachable)) throw e
    const since = r.down_since ?? new Date(now).toISOString()
    if (hasBackup && now - Date.parse(since) > PATIENCE_MS) return { next: 'backup' }
    if (!r.down_since) await save({ ...r, down_since: since })
    return { next: 'wait', seconds: 45 }
  }
}
