# Free community and share-in

The normal app uses CloudKit, which needs a paid Apple Developer team. A
free-signed sideload build uses the two free paths below instead:

- **Share in:** iOS document types put **Open in Audio to Tab** in the share
  sheet. This is the document-open action, not the App Group extension. The file
  arrives in the app and is imported directly, with no App Group involved.
- **Community:** the `SIDELOAD` build reads and writes a public Supabase table
  over HTTPS. CloudKit is never called.

The paid build is unchanged: it still uses CloudKit and the App Group share
extension.

## Backend

This checkout is already wired to a live Supabase project:

- **Project URL:** `https://xxdfevrphjbdyzzlqrxm.supabase.co`
- **Table:** `public.community_tabs`, with public read and insert policies and a
  server-side upload rate limit
  ([migrations](../supabase/migrations/))
- **Client key:** a public `sb_publishable_...` key in
  `Config/AudioToTab-Info.plist` and `project.yml`
- **Free-build entitlements:** `Config/AudioToTab-Sideload.entitlements`, which
  has no iCloud or App Group capability

The URL and publishable key are public configuration, not secrets. The app sends
the publishable key in the `apikey` header only; it is not a JWT and must not be
sent as an `Authorization: Bearer` token. Never put a `service_role` or
`sb_secret_...` key in the app.

The table is shared by the free build only. The checked-in app still defaults to
CloudKit unless it is compiled with the `SIDELOAD` condition.

### Use your own project

1. Create a free project at [supabase.com](https://supabase.com/).
2. Open **SQL Editor** and run the files in `supabase/migrations/` in filename
   order. The last file installs the upload rate limit.
3. Open **Project Settings → API** and copy the **Project URL** and the
   **publishable** key.

## SQL

The canonical schema is the tracked migration set in
[`supabase/migrations/`](../supabase/migrations/). The first file creates the
`community_tabs` table, the newest-first index, RLS, and the public read/insert
policies. The second tightens the transpose range to the app's 0–12 range for
projects created before that fix. The third adds the server-side upload rate
limit described below.

There is intentionally no update or delete policy. Moderation is done from the
Supabase table editor, where the project owner can delete spam. The rate limit
only counts Data API inserts; table-editor and direct-SQL writes bypass it, so
owner moderation is not throttled.

## Upload rate limit

The third migration,
[`20261207000000_rate_limit_community_uploads.sql`](../supabase/migrations/20261207000000_rate_limit_community_uploads.sql),
installs a `before insert` trigger on `public.community_tabs`. It records each
accepted row in `private.community_upload_attempts` and rejects the next row
when a client or the table has used its allowance:

| Limit | Default |
| --- | --- |
| Per client IP, 10-minute window | 5 rows |
| Per client IP, 24 hours | 25 rows |
| All clients, 1 hour | 100 rows |

The checked-in project has the third migration applied. A six-row bulk insert
with the publishable key and `Prefer: tx=rollback` returned HTTP 429 with
`Retry-After: 600` and kept no rows. Use the staging loop below to repeat the
full check on another project.

The trigger counts rows, not HTTP requests, so one bulk JSON insert cannot add
hundreds of rows under a single request. A rejected insert returns HTTP 429
with `Retry-After: 600`; the app maps that to “Too many tabs were shared
recently. Try again later.”

The check is inside Postgres, so it needs no dashboard toggle, no Edge Function
and no secret. The app still sends only the publishable key. The trigger counts
every Data API insert, whatever role the request uses; it does not trust a
client-supplied JWT claim. A direct SQL connection or the dashboard table editor
bypasses it because it has no Data API request context, so owner moderation is
not throttled.

### Apply or tune

Run the migrations in filename order in the Supabase SQL Editor. The third
migration creates the trigger; no separate registration is needed. It is
idempotent, so re-running it replaces the function and trigger.

To tune the limits, edit the three `constant integer` values in
`private.enforce_community_upload_limit()` and re-run the function definition
(or the whole migration). No app update is required. To disable the limit:

```sql
drop trigger if exists community_tabs_upload_limit on public.community_tabs;
```

The private attempts table stores the client IP. The trigger deletes attempts
older than two days whenever it accepts an insert; an idle or consistently
throttled table can keep older rows until the next accepted upload, so delete
them manually if a hard retention bound matters. The table has RLS enabled, no
policies, and no grants to `anon`, `authenticated`, or `service_role`; only the
`security definer` trigger function writes it.

The IP is read from `cf-connecting-ip` first, then the first
`x-forwarded-for` entry. Supabase sits behind Cloudflare, which normally sets
the former; the checked-in project recorded a real client IP on a live insert,
not the fallback bucket. Verify the header behavior in your project. If a client
can spoof the IP, the per-IP limits are weaker, but the global hourly limit
still caps total anonymous writes. Do not treat the IP as an identity or log it
elsewhere.

### Verify on a staging project

Do this against a staging project, not the live feed: the first five requests
create public rows, and the sixth uses the same IP window.

```sh
for i in 1 2 3 4 5 6; do
  curl -sS -o /dev/null -w "%{http_code}\n" \
    -X POST "$SUPABASE_URL/rest/v1/community_tabs" \
    -H "apikey: $SUPABASE_PUBLISHABLE_KEY" \
    -H "Content-Type: application/json" \
    -H "Prefer: return=representation" \
    --data "{\"title\":\"Rate limit test $i\",\"author\":\"Test\",\"tab_text\":\"e|--0--|\",\"capo\":0,\"transpose\":0,\"max_fret\":17,\"voice\":\"fullMix\",\"note_count\":1,\"schema_version\":2}"
done
```

Expect `201` five times and `429` on the sixth, with a body like
`{"code":"429","message":"Too many community uploads. Try again later."}`.
The test rows are public; delete them from the staging project afterward. If
another recent upload shares the IP, fewer than five may succeed.

### Captcha

This project uses the database rate limit, not a captcha, because the free app
talks to PostgREST directly. In this design, a captcha would require an Edge
Function, Cloudflare Turnstile or hCaptcha keys stored as server-side Edge
Function secrets, and a captcha UI in the app. Supabase Auth's anonymous sign-in
captcha is a different route, but it would require the app to adopt that auth
flow. Never put a captcha secret or a `service_role` key in the app. If abuse
continues after tuning, the Edge Function plus captcha is the next step.

## App configuration

For the checked-in Xcode project, set these keys in
`Config/AudioToTab-Info.plist`:

```xml
<key>SupabaseURL</key>
<string>https://YOUR-PROJECT.supabase.co</string>
<key>SupabasePublishableKey</key>
<string>YOUR-PUBLISHABLE-KEY</string>
```

For the xcodegen fallback, set the same values under
`targets.AudioToTab.info.properties` in `project.yml`. The checked-in values
point at the project described above.

## Verify the table

Run this from a terminal, replacing the two values:

```sh
export SUPABASE_URL='https://YOUR-PROJECT.supabase.co'
export SUPABASE_PUBLISHABLE_KEY='YOUR-PUBLISHABLE-KEY'

curl -fsS "$SUPABASE_URL/rest/v1/community_tabs?select=*&order=created_at.desc&limit=1" \
  -H "apikey: $SUPABASE_PUBLISHABLE_KEY"
```

An empty `[]` is success. `relation "public.community_tabs" does not exist`
means the SQL above was not run. A `401`/`403` means the key or grants are
wrong. The app uses exactly this path: `GET` to load a page of 60 rows and
`POST` with `Prefer: return=representation` to publish.

## Build the sideload IPA

The free build is its own target, `AudioToTabSideload`. It sets the `SIDELOAD`
Swift condition, uses the free entitlements, and links the in-process YouTube
extractor. The normal `AudioToTab` target must stay free of that package.

```sh
xcodebuild -project AudioToTab.xcodeproj \
  -target AudioToTabSideload \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath "$PWD/build/sideload" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  ARCHS=arm64 \
  IPHONEOS_DEPLOYMENT_TARGET=17.0 \
  build

APP="build/sideload/Build/Products/Release-iphoneos/AudioToTabSideload.app"
rm -rf Payload AudioToTabSideload-unsigned.ipa
mkdir Payload
cp -R "$APP" Payload/
zip -qry AudioToTabSideload-unsigned.ipa Payload
```

The first build resolves `ytdlp-apple` and downloads its Python framework; this
can take a few minutes and adds about 40 MB to the app. The target's
**Install embedded Python** phase copies Python's standard library and signs the
module frameworks into the app. If Xcode reports that it cannot find
`Python.xcframework`, let package resolution finish and build again.

The `AudioToTabSideload` build:

- uses Supabase for Community,
- skips CloudKit before constructing a container,
- works without the App Group share extension,
- uses the empty `Config/AudioToTab-Sideload.entitlements` instead of the paid
  iCloud/App Group entitlement file,
- includes the embedded YouTube extractor; only download content you have the
  right to use, and do not ship this target to the App Store.

Do not sign the free build with `Config/AudioToTab.entitlements`: a free Apple ID
cannot provision iCloud, CloudKit, or App Groups. Sideloadly adds its own
application identifier when it re-signs the unsigned app.

## Install and share

Install the IPA with Sideloadly as described in the sideload instructions.

**Import in:** The sideload target has no App Group share extension, so use
**Import from link** or **Choose audio file** inside the app. The paid build keeps
the share extension entry for files and links.

**Community:** The free build loads the newest 60 public tabs from Supabase.
**Load more** continues with older pages until the feed ends; rows are ordered
by `created_at desc, id desc`, so a page boundary cannot skip or repeat a tab.
Uploading uses the same form and validation as the CloudKit build and is
rate-limited per IP and globally.

## Free-plan notes

- The Supabase free plan is enough for a small community; an inactive project
  may pause until it is restored from the dashboard.
- The free Apple ID build expires after 7 days; reinstall with Sideloadly to
  renew it.
- The paid build keeps CloudKit, the App Group share extension, and the full
  Community path; it deliberately has no YouTube extractor.
- The embedded yt-dlp has to be updated when YouTube changes; see
  [AUDIO-LINKS.md](AUDIO-LINKS.md).
