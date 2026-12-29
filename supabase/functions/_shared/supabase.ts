import { createClient, type SupabaseClient } from 'npm:@supabase/supabase-js@2'
export type { SupabaseClient }

const env = (k: string) => {
  const v = Deno.env.get(k)
  if (!v) throw new Error(`Missing setting ${k}`)
  return v
}
export const groqKey = () => env('GROQ_API_KEY')
export const projectUrl = () => env('SUPABASE_URL')
export const admin = () =>
  createClient(projectUrl(), env('SUPABASE_SERVICE_ROLE_KEY'), { auth: { persistSession: false } })

/** Client acting as the caller, so row level security decides what it can see. Null when not signed in. */
export async function asCaller(req: Request): Promise<{ db: SupabaseClient; userId: string; isAssistant: boolean } | null> {
  const token = req.headers.get('authorization')?.match(/^Bearer (.+)$/i)?.[1]
  if (!token) return null
  const db = createClient(projectUrl(), env('SUPABASE_ANON_KEY'), {
    auth: { persistSession: false }, global: { headers: { Authorization: `Bearer ${token}` } },
  })
  const { data, error } = await db.auth.getUser(token) // checks signature, expiry and revocation
  if (error || !data.user) return null
  const part = token.split('.')[1].replace(/-/g, '+').replace(/_/g, '/')
  const claims = JSON.parse(atob(part.padEnd(Math.ceil(part.length / 4) * 4, '=')))
  return { db, userId: data.user.id, isAssistant: !!claims.client_id }
}

export async function hasAiConsent(db: SupabaseClient, userId: string): Promise<boolean> {
  const { data } = await db.from('consents').select('granted').eq('user_id', userId)
    .eq('kind', 'ai_processing').order('created_at', { ascending: false }).limit(1).maybeSingle()
  return data?.granted === true
}

export const json = (body: unknown, status = 200, headers: Record<string, string> = {}) =>
  new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json', ...headers } })

export function must<T>(r: { data: T; error: { message: string } | null }): T {
  if (r.error) throw new Error(r.error.message)
  return r.data
}
