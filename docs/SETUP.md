# Server setup

Everything here uses free plans. Do not add a payment card to any of these accounts.

## 1. Create the accounts
1. **Supabase:** new project on the Free plan. Save the database password somewhere safe.
2. **Groq** (backup): new account on the Free plan. Turn on Zero Data Retention in the data settings, then create an API key.
3. **Cloudflare:** free account, for summaries and answers and for the website in `web/`. Create an API token from the **Workers AI** template and note the account ID. Use one account only: Cloudflare forbids several to get around limits.

## 2. Publish the website
1. In `web/config.js`, fill in the project URL and the publishable key. Both are public values.
2. In `web/privacy.html` and `web/terms.html`, check the contact email.
3. In Cloudflare, create a Pages project by uploading the `web` folder. Note the address it gives you.

## 3. Deploy the server
Copy `supabase/.env.example` to `supabase/.env` and fill in:
- `AI_SERVER_URL`, `AI_SERVER_KEY`: optional, from an office PC, step 6. Leave them blank to use cloud AI only: Groq transcribes everything and voices are not told apart.
- `CLOUDFLARE_ACCOUNT_ID`, `CLOUDFLARE_API_TOKEN`: from Cloudflare
- `GROQ_API_KEY`: the key from Groq
- `GROQ_SPEECH_BACKUP`: `off` means audio never goes to Groq, and recordings wait while the office PC is off
- `CRON_SECRET`: a long random string you make up

`.env` is ignored by git. Never send it in a chat. Then, from the project folder (Supabase CLI version 3, which asks before each change to the live project):

```
npx supabase login
npx supabase link YOUR-PROJECT-REF
npx supabase db push --remote
npx supabase secrets set --env-file supabase/.env
npx supabase functions deploy --use-api
```

Last, open `supabase/scheduler.sql`, replace both placeholders, and run it in the Supabase SQL editor. Do not save the filled-in copy.

## 4. Sign-in settings (Supabase dashboard, Authentication)
These are also in `supabase/config.toml`. Put your website address there and run `npx supabase config push`, or set them by hand:
- **URL configuration:** Site URL is the Cloudflare address. Add `https://YOUR-SITE/reset/` to the redirect URLs.
- **OAuth Server:** enable it, set the authorization path to `/oauth/consent/`, and allow dynamic client registration.
- **Email:** the built-in email service sends only a few messages an hour. For judging, either turn off "Confirm email" or create the judges' accounts in advance.

## 5. App settings
Copy `app/env.example.json` to `app/env.json` and fill in the project URL, publishable key and website address.

## 6. Office PC (optional)
The privacy policy and the app say that Groq transcribes recordings. Change that wording before you connect an office PC.

Follow [ai-server/README.md](../ai-server/README.md). Then add its address and key to `supabase/.env` and run the `secrets set` command from step 3 again. If you use a quick tunnel, repeat this each time its address changes.

## Good to know
- When Cloudflare's free daily allowance is used up, Groq takes over. When both are used up, chat shows the exact words it found and summaries wait.
- If the office PC is off for more than five minutes, new recordings go to Groq, unless you turned that off.
- Free Supabase projects pause after a week without use. Open the app a day before the pitch.
- The server's service key is never needed on a phone, on the website or in this repository.
