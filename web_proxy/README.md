# Web deployment (Cloudflare Pages + Access)

The web app is static files plus one Pages Function, `functions/v3/pipeline.js`,
served at `/v3/pipeline` on the same site. The app is built with
`TURSO_URL=/` and **no token**. The function:

1. checks the Cloudflare Access login (the signed `Cf-Access-Jwt-Assertion`
   header) and, optionally, an email allow-list,
2. adds the Turso token, which is stored only as a Cloudflare secret,
3. forwards the request to Turso, and removes `base_url` from the response so
   the app never talks to Turso directly.

If any setting is missing, it refuses every request.

## Deploy

```sh
tool/deploy_web.sh           # production
tool/deploy_web.sh preview   # preview URL only
```

The script runs the tests, builds, checks that no Turso token ended up in
`build/web`, and runs `wrangler pages deploy`.

## One-time setup

1. `npx wrangler login`
2. Create the project: `npx wrangler pages project create petsa --production-branch main`
3. Create a production Turso token: `turso db tokens create petsa`. Check that
   the output starts with `eyJ`: when the CLI isn't logged in
   (`turso auth login`), it prints an error but still exits successfully.
4. Set the settings (each command prompts for the value):
   ```sh
   cd web_proxy
   npx wrangler pages secret put TURSO_TOKEN    --project-name petsa
   npx wrangler pages secret put TURSO_URL      --project-name petsa   # libsql://petsa-….turso.io
   npx wrangler pages secret put ACCESS_TEAM    --project-name petsa   # <team>.cloudflareaccess.com
   npx wrangler pages secret put ACCESS_AUD     --project-name petsa   # from the Access application
   npx wrangler pages secret put ALLOWED_EMAILS --project-name petsa   # optional, comma-separated
   ```
5. In Zero Trust → Access → Applications, add a **self-hosted** application
   covering `petsa.pages.dev` **and** `*.petsa.pages.dev` (preview URLs), with
   an Allow policy for your email(s). Copy its **Application Audience (AUD)
   tag** into `ACCESS_AUD`.
6. Deploy again so the function picks up the settings.

## Card pages (no login)

A credit card can have a read-only page for a supplementary cardholder,
served by `functions/card/[token].js` at `/card/<token>`. The owner creates,
replaces or turns off the link in the app (Accounts → the card → Card page).
The function looks the token up in `card_shares`, runs fixed SELECTs for that
one card, and returns plain HTML: the card's charges for a month, with links
to other months. Nothing on it can change data. A wrong or turned-off link
gets a 404.

For the page to open without a login, Access must skip that path:

1. Zero Trust → Access → Applications → **Add an application** →
   **Self-hosted**.
2. Name it e.g. `petsa card pages`. Add the public hostname `petsa.pages.dev`
   with path `card/*` (and the same for your custom domain if you add one).
3. Add a policy with **Action: Bypass** and **Include: Everyone**.
4. Save. A path-specific application takes precedence over the one covering
   the whole site, so only `/card/*` is opened; the app and `/v3/pipeline`
   still require the login.

The function uses the same `TURSO_URL` and `TURSO_TOKEN` secrets as the
proxy, so no new settings are needed. The `card_shares` table is created
the next time the app opens (schema version 7).

## Supplementary charges from bank texts

`functions/api/sms.js` (POST `/api/sms`) adds supplementary-card charges
from RCBC texts ("Your supplementary, … has spent PHP… at … on MM/DD
h:mmAM"). Each becomes a **Charged** expense named after the store, inside
that month's "Supplementary · <name>" collection on the card; the month
and collection are created when missing, and the same text twice is added
once. A month holding only these still counts as empty for templates.

Settings (secrets):

```sh
npx wrangler pages secret put SMS_TOKEN --project-name petsa   # see .env.sms.local
npx wrangler pages secret put SMS_CARDS --project-name petsa   # 1104=RCBC Card
```

Access must let `/api/sms` through: add `api/sms` to the Bypass application
used for `card/*`. The endpoint checks `Authorization: Bearer <SMS_TOKEN>`
instead.

iPhone Shortcut (Shortcuts → Automation → New → **Message**):

1. Sender: **RCBC Credit**; Message contains: **supplementary**; choose
   **Run Immediately**.
2. Action **Get Contents of URL**: `https://petsa.pages.dev/api/sms`,
   Method **POST**, Header `Authorization` = `Bearer <SMS_TOKEN>`,
   Request Body **JSON** with `text` = *Shortcut Input* (the message).
3. Optional: **Show Notification** with the result.

## Notes

- When the Access session expires, the app's database calls fail until you
  reload the page and sign in again.
- To revoke access to the data, invalidate the production token in Turso.
  The development token in `.env.local` is separate.
- Tests: `cd web_proxy && npm test`
