// Permanently removes the caller's audio, workspaces and account.
import { admin, asCaller, json, must } from '../_shared/supabase.ts'

Deno.serve(async (req) => {
  if (req.method !== 'POST') return json({ error: 'method_not_allowed' }, 405)
  const caller = await asCaller(req)
  if (!caller || caller.isAssistant) return json({ error: 'sign_in_required' }, 401)
  const { confirm } = await req.json().catch(() => ({}))
  if (confirm !== 'DELETE') return json({ error: 'confirmation_required' }, 400)
  try {
    const db = admin(), bucket = db.storage.from('audio')
    // Audio first: database rows disappear with the account, stored files do not.
    for (;;) {
      const folders = must(await bucket.list(caller.userId, { limit: 100 }))!
      if (!folders.length) break
      for (const f of folders) {
        const files = must(await bucket.list(`${caller.userId}/${f.name}`, { limit: 1000 }))!
        const removed = must(await bucket.remove(files.map((x) => `${caller.userId}/${f.name}/${x.name}`)))!
        if (!removed.length) throw new Error('Audio could not be removed')
      }
    }
    const { error } = await db.auth.admin.deleteUser(caller.userId)
    if (error) throw error
    return json({ deleted: true })
  } catch (e) {
    console.error('account deletion failed', e instanceof Error ? e.message : 'unknown')
    return json({ error: 'failed' }, 500)
  }
})
