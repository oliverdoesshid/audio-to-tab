# Importing audio from a link

The home screen's **Import from link** sheet accepts a public HTTPS URL and
turns it into the same audio file path as **Choose audio file**. The download and
transcription happen on the iPhone; the link is the only thing sent to the
remote host.

## What works

- A direct audio file: MP3, M4A, MP4, MOV, AAC, WAV, AIFF, FLAC or CAF.
- A public HTML page that exposes an audio file through `og:audio`,
  `og:audio:secure_url`, `twitter:player:stream`, `<audio src>` or
  `<source src>`.
- A YouTube watch link in the personal **AudioToTabSideload** build. It uses an
  in-process extractor (see below), so no resolver is needed there.
- A supported SoundCloud, Bandcamp, Vimeo, TikTok, Twitter/X, Instagram,
  Facebook, Dailymotion or Twitch page in **AudioToTabSideload**. The same
  extractor handles those hosts; direct audio and ordinary public pages still
  use the lightweight downloader.
- A link shared from Safari or another app in the normal build, when the share
  extension is installed and the app is opened from that share.
- A link opened by a Shortcuts **Open URLs** action or another app through
  `audiototab://import?url=…`; the personal build has its own
  `audiototabsideload://import?url=…` scheme.

While a link is downloading, the home card shows the transfer's percentage or
an indeterminate bar when the host does not send a size, plus a Cancel button.
The Sideload extractor also forwards yt-dlp's `[download]` percentage and ETA
lines, so a long YouTube import is not a static "Downloading audio…" card.

## Opening a link from Shortcuts

The normal app and the Sideload app each expose an import command. The nested
web link should be percent-encoded, and it must be HTTPS:

```text
audiototab://import?url=https%3A%2F%2Fexample.com%2Fsong.mp3
audiototabsideload://import?url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3Dabc123
```

`AudioImportURL` recognizes the command before the app falls back to the App
Group inbox, so a queued share cannot take precedence over the link a Shortcut
just opened. Only a `share` callback (`audiototab://share`) asks for the inbox;
any other app-scheme URL is ignored. Priority is state, not
timing: the fallback runs as soon as the scene is active, and a URL that
arrives afterwards withdraws the inbox import and puts the shared item back in
the inbox, so the URL outranks the inbox in both orders. It never cancels an
import you started yourself: links that arrive during a recording, a picked
file or a pasted link wait for that work and start in order when it ends,
after you dismiss any error it leaves. A share waiting in the App Group inbox
does not replace that card either; it is collected on the next activation. A
document URL opened from
another app is the exception: a security-scoped file URL cannot outlive the
open call, so it is ignored while an import is running; open it again when the
import finishes. Cancelling that import or starting over discards the waiting
links. The Sideload target registers only `audiototabsideload`; the normal
target keeps `audiototab`, which lets both builds be installed at once and lets
a Shortcut route a YouTube link to the build that embeds yt-dlp. No share
extension is involved in either route.

The command is read from the raw query after `url=`, so an unescaped `&` inside
the nested link stays part of that link rather than truncating it. Percent-encode
the nested link when you can, especially `#`, which would otherwise become the
command URL's fragment.

The download is capped at 128 MB. `AudioAcquirer` still enforces the normal
8-minute transcription limit, so a longer file is rejected or trimmed on exactly
the same boundary as a file import. Only `https://` links are accepted; an HTTP
link is rejected instead of silently falling back to cleartext.

## Two targets, two YouTube behaviors

The normal `AudioToTab` target is the App Store/TestFlight build. It deliberately
contains no YouTube extractor and links no Python package. A YouTube watch page
is HTML, not an audio file, and scraping it would violate YouTube's API terms
and fail App Store review. In that build a YouTube link gets a specific
explanation and no network request is made.

The personal `AudioToTabSideload` target links
[ytdlp-apple](https://github.com/Catlyn-Lab/ytdlp-apple), which runs yt-dlp on an
embedded Python inside the app. The app's YouTube path uses it, downloads a
single audio format it can decode without ffmpeg (`m4a`, audio-only `mp3`, or a
muxed `mp4`), and then follows the same `AudioAcquirer` → Basic Pitch path as
every other import. This is for development, Ad Hoc, or personal sideload
builds only. The package's own README says App Store review
rejects apps that download from YouTube. Only import content you have the right
to use.

The sideload app is about 40 MB larger than the normal app. It has no App Group
share extension, though iOS document types still offer **Open in Audio to Tab**.
Build and install it using [FREE-COMMUNITY.md](FREE-COMMUNITY.md); the target
sets the `SIDELOAD` condition and the free entitlements for you.

yt-dlp has to be updated when YouTube changes. The package version is pinned in
`Package.resolved`; update the package and its pinned Python packages together,
then rerun the iOS build. The embedded yt-dlp is not an ffmpeg distribution:
formats that require merging or conversion are intentionally not selected. The
download passes yt-dlp's 128 MB `--max-filesize` cap and selects one decodable
format (`m4a`, audio-only `mp3`, or a muxed `mp4`); a livestream is rejected from
its metadata before any download starts, and cancellation asks the package to
stop its Python job (retrying briefly while Python starts) instead of waiting
behind the sheet.

## Optional resolver

A resolver is still useful for the normal target, for another host, or when you
want to run extraction on a server instead of the phone. Any person can enter an
HTTPS resolver in the **YouTube resolver (optional)** section of the import
sheet. The value is stored in the app's preferences on that iPhone; an app
builder can also set `AudioLinkResolverURL` in **both**
`Config/AudioToTab-Info.plist` and `project.yml` as a default. The saved value
takes precedence over the compiled-in default. When a resolver is set for a
YouTube link, the app requests:

```text
GET https://your-resolver.example/resolve?url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3D...
```

The endpoint must return the audio response directly (an audio content type or a
supported file extension). The app does not send a service key, does not accept a
JSON wrapper, and does not follow a resolver result as a second page. A resolver
backed by `yt-dlp` or another extractor is your responsibility: follow the source
site's terms and only process content you have the right to use. In the personal
sideload target a resolver takes precedence over the built-in extractor; clear
the field to use the built-in path.

The resolver field is empty in this checkout and no resolver is bundled. Without
one, a YouTube link in the normal target gets a specific explanation and no
network request is made; direct audio and public-page links still work without
any configuration. The personal sideload target works without a resolver for
YouTube and its supported media hosts. A resolver still takes precedence for a
YouTube link in the sideload target; clear it to use the embedded path.

## What does not work

- YouTube and similar service pages in the **normal** target, unless a resolver
  is configured. The personal sideload target includes its own extractor.
- Spotify, Apple Music and other DRM services, even in the sideload target.
- Pages whose audio is behind a login, DRM, a signed cookie, or a JavaScript
  player that has no public audio URL in the HTML.
- HLS playlists (`.m3u8`): the importer downloads files, not a playlist and its
  segments.
- `http://`, `file://`, `data:`, local paths and app-private URLs.
- Playlists, livestreams, or links whose response is larger than 128 MB.

For a song you already own, export it to Files and use **Choose audio file**; that
path stays completely offline and never contacts the source site.

## Privacy and safety

- The pasted URL is sent to its host, to the configured resolver for a YouTube
  link, or through the in-app extractor's requests to the source site. Nothing
  else about the library is sent.
- The downloaded audio is stored in the app's temporary directory while it is
  transcribed, then copied into the normal tab library. It is not uploaded.
- The importer rejects non-HTTPS URLs, non-2xx responses, HTML pages with no
  public audio candidate, and downloads over the size cap.
- It strips the link to a file before handing it to `AVFoundation`; it never
  treats the pasted page as a local file.
- No analytics, cookies, account, or third-party SDK is involved. The embedded
  yt-dlp package is run locally; it still talks to the source site when you ask
  it to resolve a link.

## Build and test

The normal target builds without any package. The sideload target resolves and
links `ytdlp-apple`; Xcode's **Packages** progress must finish before the app is
built. Its **Install embedded Python** phase copies Python's standard library
into the app. The phase is intentionally always-run because Python's module
frameworks are installed after the normal copy phases.

The resolver key is optional and should stay empty unless you have an endpoint
you trust. The static pieces are compiled on macOS CI:

```sh
swiftc -parse-as-library AudioToTab/Analysis/NoteEvent.swift \
  AudioToTab/App/ExternalImportActivation.swift \
  AudioToTab/Audio/AudioAcquirer.swift \
  AudioToTab/Audio/AudioLinkImporter.swift \
  Tests/AudioLinkTests.swift \
  -o /tmp/audio-link-tests
/tmp/audio-link-tests
```

`Tests/AudioLinkTests.swift` uses a `URLProtocol` stub for direct files, page
audio discovery, resolver routing, cleartext rejection and the no-resolver/no-audio
failures. It also drives `ExternalImportCoordinator`, the decision the app runs and
whose steps `AppModel` only executes: a failing import URL still owns its scene
activation, so a share queued in the inbox is not collected behind it; a URL that
arrives after the fallback started restores the share before the inbox import is
stopped; a share that cannot be written back keeps its import running; a busy
activation or an unread failure card leaves the inbox alone; and a background
before the first active phase keeps the URL's activation. The step executor in
`AppModel` needs UIKit, so it is not part of this test; `tools/check-project.mjs`
guards that the URL-replacement stop keeps links that were already queued. It does
not exercise AVFoundation decoding, the UI, or a live third-party host.

The Sideload extractor is typechecked against `Tests/Stubs/YTDLP.swift`, a
compile-only module matching the package API the app uses, and its runner is
injected so cancellation and cleanup can be tested without embedded Python:

```sh
bash tools/check-youtube-extractor.sh
```

The fake-runner cases cover a successful metadata and audio download, progress
line forwarding, normal, metadata and late cancellation (including the matching
job id), yt-dlp's exit code 130, and metadata/download failures with no folder
left behind. The script does not call the real YTDLP package or make a network
request.

CI also compiles the `AudioToTabSideload` target and checks that Python, the
yt-dlp resource bundle, and the app are present; it does not run a live YouTube
request. For a live package-only smoke test, clone the pinned `ytdlp-apple` tag and
run `YTDLP_NETWORK_TESTS=1 swift test`; that uses real YouTube lookups and network
access, so it is a manual check rather than a CI gate.
