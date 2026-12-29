const $ = (id) => document.getElementById(id)
const note = (t) => { $('note').textContent = t }
const db = supabase.createClient(MEMORA.url, MEMORA.key, { auth: { storage: sessionStorage } })
const expired = 'This link has expired or was already used. Ask for a new one in the app.'
let ready = false
db.auth.onAuthStateChange((event) => {
  if (event === 'PASSWORD_RECOVERY') { ready = true; $('form').hidden = false; note('Use at least 8 characters.') }
})
setTimeout(() => { if (!ready) note(expired) }, 5000)
$('form').onsubmit = async (e) => {
  e.preventDefault()
  const button = e.target.querySelector('button'); button.disabled = true
  const { error } = await db.auth.updateUser({ password: $('password').value })
  button.disabled = false
  if (error) return note('That password was not accepted. Try a different one.')
  await db.auth.signOut({ scope: 'global' }) // sign out everywhere, in case someone else knew the old one
  $('form').hidden = true; note('Password changed. You can sign in to the app now.')
}
