const $ = (id) => document.getElementById(id)
const show = (id) => { for (const x of ['loading', 'signin', 'review']) $(x).hidden = x !== id }
const fail = (text) => { $('error').textContent = text }
const requestId = new URLSearchParams(location.search).get('authorization_id')
// Session storage only: closing the tab signs out of this page.
const db = supabase.createClient(MEMORA.url, MEMORA.key, { auth: { storage: sessionStorage } })

async function review() {
  const { data: { session } } = await db.auth.getSession()
  if (!session) return show('signin')
  const { data, error } = await db.auth.oauth.getAuthorizationDetails(requestId)
  if (error) { show(null); return fail('This request has expired or is not valid. Start again from your AI assistant.') }
  if (data.redirect_url) return location.replace(data.redirect_url) // approved earlier
  $('client').textContent = data.client.name || 'An unnamed app'
  $('who').textContent = data.user.email
  $('target').textContent = new URL(data.redirect_uri).host || data.redirect_uri
  show('review')
}

const decide = (method) => async () => {
  fail('')
  $('allow').disabled = $('deny').disabled = true
  const { error } = await db.auth.oauth[method](requestId) // redirects back on success
  if (error) { $('allow').disabled = $('deny').disabled = false; fail('That did not work. Try again.') }
}
$('allow').onclick = decide('approveAuthorization')
$('deny').onclick = decide('denyAuthorization')
$('switch').onclick = async () => { await db.auth.signOut({ scope: 'local' }); show('signin') }
$('signin').onsubmit = async (e) => {
  e.preventDefault(); fail('')
  const button = e.target.querySelector('button'); button.disabled = true
  const { error } = await db.auth.signInWithPassword({ email: $('email').value.trim(), password: $('password').value })
  button.disabled = false; $('password').value = ''
  if (error) return fail(error.status === 400 ? 'Email or password is not right.' : 'Could not sign in. Try again shortly.')
  review().catch(() => fail('Something went wrong. Reload the page.'))
}
if (window.top !== window) { show(null); fail('This page cannot be shown inside another site.') }
else if (!requestId) { show(null); fail('Open this page from your AI assistant to connect it.') }
else review().catch(() => { show(null); fail('Could not reach MEMORA AI. Check your connection and reload.') })
