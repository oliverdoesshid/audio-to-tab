# Real-device release gate

Run the P0 sections (1–9, including 3b) on a **TestFlight build**, not a simulator
or a local debug build. Section 3b uses the **AudioToTabSideload** build for its
YouTube and screen-awake rows, and the normal TestFlight build for its resolver
and paid share-extension rows. This is the manual gate
for the microphone, the eight-minute boundary, link import, the share extension, audio
output, source switching, and route changes. A row is **Pass** only when every item in
its Pass criteria column is observed. Any item in its Fail criteria column makes the row
**Fail**. **Blocked** is not a pass.

## Build under test

| Field | Value |
| --- | --- |
| TestFlight version / build | |
| Previous TestFlight build for upgrade | |
| App bundle ID | `com.oliverdoesshid.audiototab` |
| Sideload bundle ID (section 3b L3, L8) | `com.oliverdoesshid.audiototab.sideload` |
| Share extension bundle ID | `com.oliverdoesshid.audiototab.share` |
| App Group | `group.com.oliverdoesshid.audiototab` |
| Sideload URL scheme | `audiototabsideload` |
| Distribution | Internal or External |
| Device / model | |
| iOS version | |
| Available routes | Speaker, wired, Bluetooth model |
| Tester / date | |
| Evidence folder | |

Test at least one iPhone on the minimum supported iOS (17.x) and one on the current iOS
release. If the iPad target is shipping, repeat sections 2 through 8 on an iPad. Use the
same TestFlight build for every row except the explicit upgrade row.

## Test material

Prepare these before starting:

- A 10–20 second clean solo-instrument recording. Use the in-app recorder for at least
  one of these clips.
- Four files with the **same content** and exact durations of **479 s, 480 s, 481 s, and
  482 s** — that is **7:59, 8:00, 8:01, and 8:02**. Verify each duration with `ffprobe`;
  do not trust a filename alone.
- A short file in every format listed in the app footer: **M4A, WAV, MP3, AIFF, and
  FLAC**. Those five are the claim under test.
- One corrupt or truncated audio file and one non-audio file, such as a PDF, for the
  negative share tests.
- The **8:00** file for the large-share test.
- A Voice Memo and a document in Files, for the two share hosts. Add a second Voice Memo
  longer than **8:02** for the share-rejection case; an exact duration is not needed
  because the file must be rejected.
- Built-in speaker, wired headphones, and a Bluetooth route such as AirPods.
- The previous TestFlight build installed before the candidate, for the upgrade test.

Optional exact-length WAV generator:

```sh
for seconds in 479 480 481 482; do
  ffmpeg -y -f lavfi -i "sine=frequency=440:duration=${seconds}" \
    -ar 22050 -ac 1 -c:a pcm_s16le "boundary-${seconds}.wav"
done
ffprobe -v error -show_entries format=duration -of default=nw=1:nk=1 boundary-481.wav
```

The import boundary in `AudioAcquirer` is deliberate: 480 seconds is the cap, 481 seconds
is accepted and the decoded samples are truncated to 480 seconds, and 482 seconds is
rejected. The original source file is not rewritten; a 481-second import can therefore
show an 8:00 tab and an 8:01 original. Confirm that behavior rather than assuming a round
8:00 cutoff.

The tab **synth** has a separate 320-second (5:20) playback cap in
`TabAudioRenderer.maximumDuration`. For any import longer than 5:20, the Tab transport
intentionally stops at 5:20 while the Original transport keeps the source duration. Do
not use the tab transport length as proof of the import limit; I1–I3 verify the import
and original, and B6 verifies the synth cap explicitly.

## Gate rules

- **P0 rows** must all be `P`. A P0 failure is a release blocker for a crash, hang longer
  than 120 seconds, lost or duplicated source audio, silent transport with a running
  clock, microphone left open, or an unreadable saved tab. The only exception is T4 on a
  first TestFlight build: enter `N/A` there, and note that no previous build existed.
- **P1 rows** are visible quality or performance issues that do not block a build. Record
  the issue and an owner; the release owner must make an explicit ship decision. A P1
  `B` is acceptable only with an owner and a follow-up plan. The section heading gives
  the default priority; exceptions are marked in the ID: **E3 is P1** and **X4 is P0**.
- Use `P` for Pass, `F` for Fail, and `B` for Blocked in every Result cell. Use `N/A` only
  for T4 on a first build. Add the exact error text, elapsed time, route name, or file
  duration in the evidence log.
- A failing row must be repeated once after force-quitting the app. If both attempts
  fail, record the evidence and mark the gate No-go.
- Capture a screen recording and the device console around every failure inside the
  evidence folder. Name files `<TestID>-<YYYYMMDD>-<short>.mov` and `.txt`, and list them
  in the evidence log. For audio failures, include a recording made from the test device.
- Do not mark a row Pass from source inspection. Every Pass requires observed behavior on
  the TestFlight build.

## 1. TestFlight install and upgrade (P0)

| ID | Steps | Pass criteria | Fail criteria | Result |
| --- | --- | --- | --- | --- |
| T1 | In App Store Connect, open the candidate build and wait for processing. | Build is ready for testing, version/build match this sheet, and there is no Missing Compliance warning. | Processing failed, compliance is unresolved, or the version/build differs. | |
| T2 | Delete the app from a clean device, install the build from TestFlight, and launch it. | App installs, reaches the home screen, and displays no signing or App Group error. | Install fails, launch crashes, or a signing or container error appears. | |
| T3 | After one launch, share an audio file from Files and look for the extension. | **Audio to Tab** is listed as a share destination and opens its sheet. | Extension is missing, cannot open, or crashes before showing progress. | |
| T4 | This row applies only when a previous TestFlight build exists. Install the previous build, save one recording, install the candidate over it, and open the saved row. | Recent still lists the tab; it opens with its voice, fret range, capo, transpose, and original audio; the version 1 to 2 schema migration is transparent. | The row is missing, opens empty or corrupt, loses settings, or cannot play its source audio. On a first build with no previous version, enter `N/A`; this is the only N/A exception. | |
| T5 | Use a clean install with no previous app data. | Recent is empty; the entry screen says the model is present; no stale result or error appears. | Old tabs appear, “Model missing” appears, or an unexpected error replaces the entry screen. | |
| T6 | Enable airplane mode and repeat a short import and a short playback check. | The import, model, tab, and both playback sources work with no network. | Any feature requires a network request or reports a connectivity error. | |
| T7 | Use the intended distribution path: internal tester for an internal build, or an external tester with an approved build for external distribution. | The tester accepts the invitation, installs the exact candidate, launches it, and completes one recording or import. | Invitation, Beta App Review, install, or launch fails. | |

## 2. Recording (P0)

| ID | Steps | Pass criteria | Fail criteria | Result |
| --- | --- | --- | --- | --- |
| R1 | On a fresh install, tap **Record**. | The iOS microphone prompt appears and names Audio to Tab; after **Allow**, the red recording state, timer, and meter start. | No prompt, a crash, the wrong usage description, or recording cannot start after permission. | |
| R2 | Deny microphone access. Confirm the explanation and **Settings** button. Enable access in Settings, return, and record. | The app explains that microphone access is off, offers Settings, clears the notice on return, and records after access is granted. | Denial crashes, gives no recovery path, or the app stays stuck after permission is granted. | |
| R3 | Record while playing and while silent. | The timer advances by about one second per second and the meter visibly rises with playing and falls for silence. | Timer is frozen, meter never moves, or meter stays pinned at one value. | |
| R4 | Record 10–20 seconds of a clean instrument, then tap **Stop and transcribe**. | A working state appears, the app reaches a tab within 120 seconds, the title is exactly **Recording**, at least one note is arranged, and Tab playback is available. | Hang over 120 seconds, crash, empty tab, wrong title, or a completed recording cannot reach a result. | |
| R5 | Start recording, then tap **Cancel**. | No result or Recent row appears, the recording state ends, and the microphone indicator turns off within 2 seconds. | A tab appears, a Recent row is left behind, or the microphone stays active. | |
| R6 | Import or record a clip shorter than 1.5 seconds; separately test silence. | The app shows the short-clip or silent-audio error, shows no empty tab, and leaves the transport usable. | An empty tab, a crash, or an unexplained silent result. | |
| R7 | Start recording, lock the device, wait 5 seconds, then unlock. Return to the app. | Recording either continues to a usable file or stops cleanly and is discarded; there is no crash, no stuck recording UI, and no microphone indicator left on when stopped. | Crash, orphaned microphone, frozen timer, or a recording state that cannot be stopped. | |
| R8 | While recording, inspect the import card and **Try the sample**; then cancel, and repeat with Stop and transcribe until the result or error appears. | Both are disabled while recording; both are enabled after cancel or after processing finishes, with the microphone released. | Import or sample starts during recording, or the controls stay disabled after cancel or after processing finishes. | |

## 3. Eight-minute import boundary (P0)

Import through **Choose audio file**, not the share sheet, for this section.

| ID | Steps | Pass criteria | Fail criteria | Result |
| --- | --- | --- | --- | --- |
| I1 | Import the exact **7:59** file (479 s). | It reaches a tab without an import error, and the original source is available, playable, and 7:59 long. | Error, empty tab, missing original, or crash. | |
| I2 | Import the exact **8:00** file (480 s). | It reaches a tab without an import error, and the original source is available, playable, and 8:00 long. | Error, empty tab, missing original, or crash. | |
| I3 | Import the exact **8:01** file (481 s). | It is accepted without an error, the original is playable at its 8:01 duration, and Tab reaches its expected 5:20 synth cap rather than rejecting the file. | Rejection, hang, crash, or missing original. A tab shorter than the source is expected and is checked separately in B6. | |
| I4 | Import the exact **8:02** file (482 s). | The app rejects it with the “Keep it under 8 minutes” message, shows no partial tab, and leaves the import controls usable. | It is accepted, a partial tab appears, the message is unrelated, or the app hangs. | |
| I5 | Import a short clip in M4A, WAV, MP3, AIFF, and FLAC, the five formats named in the app footer. | Every listed format reaches a tab and both sources are available and playable. | Any listed format fails without a clear, actionable message, or a supported format produces an empty tab. | |
| I6 | Time the 8:00 import and interact with the app immediately afterward. | The result arrives within 180 seconds, with no crash or jetsam, and the UI responds within 2 seconds after completion. Record elapsed time and any memory warning. | Crash, jetsam, a stuck spinner over 180 seconds, or an unresponsive UI after completion. | |
| I7 | Start the 8:00 import, watch the working card through its steps, then tap **Cancel** while it says **Listening for notes**. | The card names each step and shows the step count, Cancel clears it at once, no tab or Recent row appears, and another import starts immediately. | The card stays until the transcription finishes, a tab or Recent row appears, or the import controls stay disabled. | |

## 3b. Link import (P0)

Run this section on the **AudioToTabSideload** build for the YouTube and
screen-awake rows, and on the normal **AudioToTab** TestFlight build for the
resolver row. Use a direct audio link and a page you control; do not use private
or unlicensed material.

| ID | Steps | Pass criteria | Fail criteria | Result |
| --- | --- | --- | --- | --- |
| L1 | Tap **Import from link**, paste a direct HTTPS MP3 or M4A link, and start the import. | The working card says **Downloading audio…**, then the tab appears; Original plays the downloaded file and no browser or document picker is needed. | No download, wrong title, missing original, or a crash. | |
| L2 | Paste a public page whose HTML exposes `og:audio` or an `<audio src>` and import it. | The page title becomes the tab title, the audio is downloaded, and Original plays it. | The page is treated as audio, no candidate is found, or the app crashes. | |
| L3 | On the **AudioToTabSideload** build, paste a YouTube watch link with no resolver configured. | It reaches a tab through the embedded extractor without a separate resolver, and Original plays the downloaded audio. | The build asks for a resolver, the extractor fails without an actionable message, or the app crashes. | |
| L4 | On the normal TestFlight build, paste a YouTube link with no resolver; then configure an HTTPS resolver that returns audio and repeat. | Without a resolver, the sheet explains the limitation and makes no request. With a working resolver, the link reaches a tab and Original plays the resolver audio. | The normal build silently downloads HTML or makes a request without a resolver, or a working resolver cannot be used. | |
| L5 | Paste an `http://` link, then a public page with no audio, then a link over 128 MB if available. | Each is rejected with a specific message, the controls remain usable, and no partial tab is saved. | Cleartext is fetched, a page with no audio hangs, or an oversized file is accepted. | |
| L6 | Share a public URL into Audio to Tab from Safari on the paid build. | The app opens at the link import flow and exactly one tab is created after the download. | The link is lost, the app opens the wrong flow, or two tabs are created. | |
| L7 | Run `audiototab://import?url=…` on the normal build from Shortcuts or Safari. Run `audiototabsideload://import?url=…` on the Sideload build while an older shared file is waiting in the App Group inbox. Repeat by opening the app from that waiting share and firing the link as soon as the share import appears. | The named link is the tab on screen in the correct build. A link that lands during the inbox import stops it and leaves the shared item in the inbox for the next launch; a share that had already finished stays in Recent. | The command is ignored, the inbox item is the tab on screen, the interrupted share is lost, the wrong build opens, or two imports run at once. | |
| L8 | Set **Settings → Display & Brightness → Auto-Lock** to **30 seconds**. On the **AudioToTabSideload** build, start a YouTube link import and use **Choose audio file** to pick the **8:00** file from iCloud while it is not downloaded; leave the phone untouched, and repeat with a longer video or a slower iCloud copy if either import finishes before 30 seconds. Then let an import finish, cancel one while it is **Listening for notes**, fail one with the corrupt test file (wait for the failure card), and background one while the working card is still visible by returning to the Home screen (on iPad, use one app window). | During each running import the screen stays on and the working card stays visible past 30 seconds. After finish, Cancel, failure, or backgrounding, the app releases the hold: with no input, the device locks within 45 seconds. | The screen locks or dims during an import, or the device stays awake more than 45 seconds after finish, Cancel, failure, or backgrounding. | |

## 4. Share from Files and Voice Memos (P0, except E3)

| ID | Steps | Pass criteria | Fail criteria | Result |
| --- | --- | --- | --- | --- |
| E1 | In Voice Memos, share a memo to **Audio to Tab**, then wait for the app. If the sheet shows the fallback, open Audio to Tab yourself. | The extension shows its title and progress; the app opens and transcribes, or the exact fallback appears and opening the app transcribes it; exactly one Recent row is created. | Extension missing, the sheet dismisses with no message, a fallback is never picked up, no result, or a duplicate row. | |
| E2 | Repeat the same procedure from Files with an audio document. | The same hand-off, progress, result, and exactly one Recent row. | Any part of the Files hand-off fails or duplicates the result. | |
| E3 (P1) | Try the fallback path by sharing from a host known to decline `extensionContext.open`. If no available host declines the open, mark this row Blocked with an owner; it does not block the P0 gate. | The sheet says **Saved. Open Audio to Tab to transcribe it.** when it cannot open the app; the next app activation transcribes the file exactly once. | The file is lost, the sheet lies, the app never picks it up, or it transcribes twice. | |
| E4 | After E1 or E2 finishes, force-quit and relaunch the app; leave it idle for 10 seconds. | The Recent count is unchanged and no second transcription starts. | The same share is collected or transcribed again. | |
| E5 | Share the exact **8:00** file, then the **8:02** file, from Files; then share a Voice Memo longer than **8:02**. | The Files 8:00 share produces one result and one Recent row with an 8:00 original; the Files 8:02 and Voice Memos long share are rejected with the under-8-minutes message and leave no partial result. | Any share crashes or hangs, the 8:00 share misses its result, or either over-limit share is accepted. | |
| E6 | Share a PDF or a corrupt/truncated audio file. | The extension or app reports that the share is not readable audio, does not crash, and does not create a tab. | Crash, silent dismissal, empty tab, or a saved corrupt record. | |
| E7 | Open an existing result, then share a new audio file. | The old result is replaced by the working state, the new file wins, and only the new tab is current. | The old tab remains interactive, the new share is ignored, or both results are visible. | |
| E8 | Start a recording, then share an audio file into the app. | The recording is cancelled, the microphone is released, and the shared file becomes the current import. | Recording continues behind the import, the microphone stays open, or the old recording wins. | |

## 5. Tab synth (P0)

Use a finished recording or import so both source options exist.

| ID | Steps | Pass criteria | Fail criteria | Result |
| --- | --- | --- | --- | --- |
| B1 | On a new result, keep **Tab** selected and watch the transport until **Rendering guitar audio…** clears, then play. | Play is disabled while rendering; after rendering it plays an audible plucked-string synth, the clock advances, and exactly one system highlights and follows the clock. | Silent playback with a running clock, play enabled before the buffer is ready, frozen clock, wrong source, or crash. | |
| B2 | Let the tab play to its end, then press play again. | The transport stops cleanly at the end and pressing play starts again at 0:00. | Transport remains stuck at the end, restarts mid-file, or does nothing. | |
| B3 | Tap Stop during tab playback, then tap play. | Audio stops immediately, the clock resets to 0:00, and play starts from the beginning. | Audio continues, clock keeps moving, or playback resumes at the old position. | |
| B4 | Change voice from Full mix to Melody, then change Max fret. After each change, wait for the render and play. | The tab stops at 0:00, the rendering state appears, the old synth is never heard, and the rebuilt tab follows the new arrangement. | Old audio plays, the clock continues from the old position, the render never completes, or the tab plays a stale arrangement. | |
| B5 | Open a result with dropped notes or an all-dropped arrangement and inspect playback. | The drop report is visible; when every note is dropped, the play button is disabled and the status line explains why; lowering capo or transpose restores playback. | Playback runs silently with an empty tab, or the result becomes a dead end. | |
| B6 | Import the exact 8:00 file. Note Tab's total time, play it to the end, then restart and switch to Original and back at about 2:00. | Tab's total is 5:20 and it resets to 0:00 at the end without a hang; Original still reports and plays 8:00; the 2:00 switch preserves the musical position. | Tab claims 8:00, hangs at the end, Original is shortened, or the 2:00 switch loses position. | |

## 6. Original playback (P0)

| ID | Steps | Pass criteria | Fail criteria | Result |
| --- | --- | --- | --- | --- |
| O1 | Switch the source picker to **Original** and play. | The original recording is audible, the clock advances, and the same system highlight follows the original clock. | No audio, synth audio mixed in, static clock, or no highlight. | |
| O2 | Let Original reach its end, then press play again. | The source stops at its end and pressing play restarts it at 0:00. | End state sticks or restarts at the wrong point. | |
| O3 | Pause and resume Original; then tap Stop and play again. | Pause/resume preserves the position; Stop resets to 0:00 and the next play starts from the beginning. | Position is lost, playback continues after Stop, or the transport cannot restart. | |
| O4 | Let Original play for at least 10 seconds while comparing the tab highlight and the heard source. | The highlight visibly tracks the source clock within 0.25 seconds and both transports show the same current time after switching. | Highlight lags by more than 0.25 seconds, uses a different clock, or disappears. | |
| O5 | For an imported or shared result, compare Original with the same source opened in Files or Voice Memos. For a recording, compare Original's duration with the timer shown at Stop. | Import or share: duration and audible content match the source file. Recording: duration matches the timer within 1 second and the audio is the recorded take, not the synth. | Wrong file, shorter than the source, missing audio, or synth audio standing in for the recording. | |

## 7. Source switching (P0)

For imports longer than 5:20, run the switching rows inside the first 5:20. The tab synth
cap is expected behavior; it is not a source-switch failure.

| ID | Steps | Pass criteria | Fail criteria | Result |
| --- | --- | --- | --- | --- |
| S1 | While Tab is playing, switch to Original, then back to Tab. | The musical position stays within 0.25 seconds, playback continues, only one source is audible, and the new source plays from that point. | Position jumps or resets, both sources play, the old source continues silently, or the switch is ignored. | |
| S2 | Pause on Tab, switch to Original, then play; repeat in the other direction. | The paused position is preserved, playback starts at that position, and the highlight follows the selected source. | Position resets, playback starts at 0:00, or the wrong source plays. | |
| S3 | Immediately after a new result appears, watch the source picker while Tab is still rendering. | Original is selectable and playable while Tab renders; Tab is disabled until its buffer for the current document is ready; no stale audio plays. | Tab is playable before ready, Original is unavailable, or the picker plays audio from a previous document. | |
| S4 | Change voice or Max fret, then switch between Original and Tab and back. | The rebuilt tab stops at 0:00, Original can play during the render, Tab stays disabled until the rebuilt buffer is ready, and switching back plays the new arrangement. | The old synth plays, the tab resumes at the old point, or Tab becomes enabled too early. | |
| S5 | Stop from Tab, switch to Original, and stop; repeat in reverse. | Both clocks show 0:00, neither source resumes, and the next play starts from the beginning. | Any clock keeps moving, audio continues, or a source auto-resumes. | |
| S6 | Rapidly switch Tab and Original several times while playing, then stop. | The app remains responsive, one source is audible at a time, and the transport is usable afterward. | Crash, overlapping audio, stuck spinner, or unrecoverable transport. | |
| S7 | Pause on Tab, scrub to about the middle, play; switch to Original, scrub to a different point, play; switch back to Tab. | The slider and clock follow the active source, the highlighted system jumps to the scrubbed position, a paused scrub stays paused, a playing scrub resumes on release, and a source switch keeps the playhead. | The highlight stays at the old system, audio restarts at 0:00, the old source keeps playing, or the slider moves a different clock. | |
| S8 | With each source playing, drag to the end, release, then press play. | At the end the last system stays highlighted; Tab and Original then replay from 0:00; the highlight returns to the first system; the end message clears; neither transport is a one-press no-op. | Either source stays at the end after Play, play does nothing, or the highlight is missing at the end. | |
| S9 | Set capo/transpose until no notes fit, switch to Original, then seek and play. | Original plays and seeks normally; the empty Tab shows its no-notes message and cannot play; switching back restores the explanation without enabling Play. | Original is disabled by the empty tab, or the no-notes message hides the Original clock. | |

## 8. Community sheets (P0)

Use two iCloud accounts or a second device for C2. Community records are public; do
not use private audio or titles in this pass.

| ID | Steps | Pass criteria | Fail criteria | Result |
| --- | --- | --- | --- | --- |
| C1 | Finish or open a tab, open **Share to community**, read the confirmation, then publish. | The form names the public fields (title/display name, tab text, note count/date, capo/transpose/maximum fret/voice, CloudKit creator) and says audio, raw note events and the dropped-note audit are not uploaded; publishing succeeds and the sheet appears after refresh. | Audio or note events are uploaded, no confirmation appears, the upload silently fails, or the app crashes. | |
| C2 | With a second iCloud account/device, open **Community** and open the C1 sheet. | The title, author, date, settings and tab text appear; the sheet is read-only and has no audio control. | The sheet is invisible, plays audio, or exposes local information. | |
| C3 | Sign out of iCloud, then try **Share to community**. | The form reports that iCloud is required and publishes nothing. | The app hangs, crashes, or reports a generic failure with no guidance. | |
| C4 | Try an empty title, an overlong title, and an all-dropped tab. | Invalid submissions stay local, the reason is shown, and no community record is created. | Empty or oversized records appear, or the button silently does nothing. | |
| C5 | Turn on Airplane Mode, open **Community**, then reconnect and refresh. | The previous list stays visible or the inline error explains the failure; refresh recovers; no crash. | The feed disappears permanently, the app hangs, or retry never works. | |
| C6 | With more than 60 public records, open **Community** and tap **Load more**. | Older sheets append without duplicates, the button remains until the feed cursor is exhausted, and a toolbar refresh returns to the newest page. | Only the first 60 sheets are reachable, duplicates appear, Load more loops, or the app crashes. | |

## 9. Route changes (P0)

The playback path does not install custom `AVAudioSession` route or interruption
observers; the tuner does. Record the actual OS behavior; a route change must not crash,
leave a silent running clock, or keep the microphone open.

### Playback routes

| ID | Steps | Pass criteria | Fail criteria | Result |
| --- | --- | --- | --- | --- |
| A1 | Start Tab or Original on the speaker, then connect AirPods. | Audio moves to AirPods or pauses with the clock stopped. | The clock keeps running in silence, audio disappears with a playing state, or the app crashes. | |
| A2 | Start playback on AirPods, then disconnect them. | Audio pauses or continues on the speaker; the clock is consistent with what is audible. | Silent running clock, stuck transport, or crash. | |
| A3 | Start on wired headphones and unplug them. | Audio pauses, stops, or moves to the speaker; the app does not crash and the transport state is clear. | Crash, silent playback, or an unrecoverable transport. | |
| A4 | Connect or disconnect a route while paused, then press play. | Playback goes to the current route and starts at the paused position. | Audio goes nowhere, uses the old route silently, or restarts at 0:00. | |
| A5 | During playback, take a phone call or invoke Siri; end the interruption and resume. | Audio pauses or stops; after the interruption, playback resumes without restarting the app. | Audio continues over the interruption, or the app cannot resume. | |
| A6 | Play with the screen locked and with the app backgrounded; return to the app. | The current source behaves consistently, audio is audible or visibly paused, and the transport is usable on return. | Crash, silent state, stuck clock, or an unusable transport. | |

### Recording routes

| ID | Steps | Pass criteria | Fail criteria | Result |
| --- | --- | --- | --- | --- |
| A7 | With AirPods connected, record a short clip. Record the actual input route shown by iOS. | The meter responds and the resulting file transcribes. The recorded route is noted even if it is the iPhone microphone rather than Bluetooth. | Dead meter, no usable file, or crash. | |
| A8 | Connect or disconnect a headset while recording. | Recording continues to a usable file or fails visibly; it never continues with a dead meter or leaves the microphone open. | Stuck recording state, orphaned microphone, silent dead meter, or crash. | |
| A9 | After recording, play Tab and Original and switch routes. | The audio session moves from record to playback without an app restart and both sources behave correctly. | The session remains in record, playback is silent, or a restart is required. | |

## 10. Song recognition (P1, except N4)

Run these with a signed build on a device. Catalog matching does not work in the
Simulator, so a Simulator result is **Blocked**, not a pass. Use a well-known commercial
recording for N1; a private recording is expected to fall back to its filename.

| ID | Steps | Pass criteria | Fail criteria | Result |
| --- | --- | --- | --- | --- |
| N1 | Import or record a well-known track of at least 15 seconds and finish the transcription. | The tab appears at once with the filename as its title; the song card shows **Identifying song…** and then a cover, song name and artist, usually an album and release date, and the source line reads **Matched with Shazam**. The Recent row updates too. | The card never settles, no song card appears, the result is withheld until the lookup ends, or the name and artist describe a different recording. | |
| N2 | Finish a clip shorter than 3 seconds. | The tab is still produced, the title falls back to the filename, and the card says the clip is too short to identify. | The import fails or hangs, or a wrong match is shown. | |
| N3 | Turn on Airplane Mode, then finish a clip. | The tab is produced immediately, the filename remains the title, and the card explains that the catalog could not be reached; no crash. | The import waits on the lookup, **Identifying song…** runs longer than about 25 seconds, or the app crashes. | |
| N4 (P0) | On a recognized tab, tap the pencil, change the song name, artist, album and date, choose your own photo, then save. | The date field accepts `1991`, `1991-09` and `1991-09-10` and rejects impossible ones; the card and the tab title update; the Recent row shows the new cover; the tab's notes and audio are unchanged. | The save fails, the tab loses notes, the old cover returns, or the header title does not follow the correction. | |
| N5 | Force-quit, reopen the corrected tab from Recent. | The corrected title, artist, album, date and cover are still there, and the source line reads **Details edited**. | The Shazam match reappears over the correction, the cover is missing, or the record fails to open. | |
| N6 | Open the editor for a saved tab, tap **Remove photo**, and save. | The card and the Recent row fall back to placeholder art; the tab and its source audio are unchanged. | The old cover stays, a stale cover file breaks the reopen, or the audio or notes change. | |
| N7 | Open a saved tab whose title is still its filename: use the offline-failed tab from N3 after reconnecting, or a schema 1/2 record migrated from an older build. Tap **Identify with Shazam** on the song card. | The card shows **Identifying song…** and clears within about 25 seconds; a match updates the card, tab title and Recent row with the name, artist and cover, while a failure leaves the tab usable and explains why. The action is absent on a hand-edited or already matched tab. | The action is missing on an unidentified saved tab, shown for a corrected tab, a manual correction is replaced, the card never settles, or the tab's notes or audio change. | |

## 11. Regression checks (P1, except X4)

| ID | Steps | Pass criteria | Fail criteria | Result |
| --- | --- | --- | --- | --- |
| X1 | Share MIDI from the result menu and open it in a MIDI-capable app. | File opens, tempo reads 120 BPM, notes start at the arranged times, and pitches follow the visible arrangement after a voice or fret change. | Invalid file, wrong tempo, missing notes, or unchanged old arrangement. | |
| X2 | Set capo 2 and transpose +2; open the dropped-note disclosure; change capo back. | Frets count from the capo, dropped notes are named with reasons and per-note details, and notes return when the capo is removed. | Frets are absolute, notes disappear silently, or the disclosure is empty or wrong. | |
| X3 | With capo set, inspect the chord strip and change capo. | Chord symbols and grids redraw, the capo bar appears only when the grip starts at the capo, and high shapes show their base fret. | Stale diagrams, false barres, or a capo bar on a grip above the capo. | |
| X4 (P0) | Finish a recording, an import, and a share; force-quit; reopen each Recent row; delete one. | All three appear with the expected title and notes; reopening restores tab, voice, fret range, and original audio, plus the capo/transpose saved at finish; deletion removes the row and its source. Changes made only on the result screen are previews and are not expected in the saved record. | Missing row, corrupt reopen, lost audio, or a row that cannot be deleted. | |
| X5 | Inspect the Recent cap message and, if feasible, fill the library to its limit. | The 30-tab / 500 MB message is present and the oldest tab is evicted first when the cap is exceeded. | Wrong cap text, silent data loss, or the newest save disappears. | |

## 12. Guitar tuner (P1)

| ID | Steps | Pass criteria | Fail criteria | Result |
| --- | --- | --- | --- | --- |
| U1 | On a fresh install, tap **Tune your guitar**. | The microphone prompt names Audio to Tab; after **Allow**, the screen settles on **Listening…**, the level responds when a string is played, and no recording or tab is created. | No prompt, wrong usage text, a crash, a recording starts, or the screen stays on **Opening the microphone…**. | |
| U2 | Play each open string one at a time, from low E to high E. | Automatic mode selects the matching string, the note label and frequency are plausible, and the needle reaches green within ±5 cents when the string is in tune. A deliberately strong second harmonic stays on the lower string instead of jumping an octave, and a borderline reading does not flip the target. | Wrong string, an octave error, a stuck needle, or no green zone at a correctly tuned string. | |
| U3 | Tap the A string, play A, then tap **Auto** and play the low E. | The manual target stays on A while the detected note updates; Auto follows the low E again, and only after two clearly closer readings rather than one noisy frame. | Manual selection jumps away, Auto stays fixed, or the target and gauge disagree. | |
| U4 | Stay silent, then talk near the phone and tap the body. | The screen shows **Play a string** or **Listening…** with no stable invented note; the needle settles or disappears instead of freezing. | A false note remains pinned, the level never moves, or silence produces a confident tuning result. | |
| U5 | Tap **Done** from the tuner, then record a short clip and play a saved tab. | The microphone indicator turns off within 2 seconds; recording and both playback sources work normally afterward. | The microphone stays on, recording cannot start, playback is silent, or the audio session remains stuck. | |
| U6 | With a string ringing, lock and unlock the phone, then open Control Center and return. | The tuner releases the microphone in the background and resumes, or shows a clear retry, without a crash, a doubled signal, or a frozen readout. | Crash, a stuck analyzer, the microphone stays open, or audio from the app plays over the tuner. | |
| U7 | Start the tuner with headphones connected, then unplug them; repeat by switching the input route. | The tuner either continues on the new input or stops with a clear retry; the app never crashes or keeps a stale route. | Crash, silent tuner with no message, or a permanently stuck session. | |
| U8 | Deny microphone access, confirm the message and **Open Settings**, grant access, then return. | The explanation is actionable, Settings opens, and returning starts the tuner without another force-quit. | No recovery path, the screen stays denied after access is granted, or the app crashes. | |
| U9 | Open the tuning menu and switch **Standard → Drop D → Half-step down → Standard**, then tune the low string in each preset; repeat with the low string manually selected. | The menu shows the current preset and its reference notes; the low target changes to D2 in Drop D and E♭2 in half-step down; the gauge, string picker and manual selection update in place without closing, pushing or duplicating the tuner screen. | Menu missing, stale frequencies or labels, wrong low string, a reset microphone, or a second tuner screen. | |
| U10 | Select the A string and tap **Play A2 reference**. Then tap **Auto**, play the low E, tap the reference, and tap **Stop reference** during playback. In Auto with no reading, open **Choose reference string** and play one; dismiss the tuner during a tone, and background it during another. Separately deny microphone access, open the tuner, select a string manually and play its reference. | A clear tone at the selected pitch plays; the level meter reads **Idle** and the microphone indicator is off while it sounds; the tone does not feed back or pin a note. When it ends or Stop is tapped, the microphone restarts, Auto returns to listening, and a manual A selection is unchanged. The Auto menu plays the chosen string without changing Auto. Done or backgrounding silences the tone and closes the microphone. With access denied, the reference still plays for a manually selected string and the copy does not promise a microphone restart. | No audible tone, microphone stays on or hears the tone, Auto stays locked to the reference, the Auto menu changes the mode, the tone continues after Stop/Done/background, the microphone reopens after Done, or the microphone never restarts while access is available. | |
| U11 | Open the tuning menu and create **Drop C** (C2 G2 C3 F3 A3 D4); play the low C2. Create **Drop B** (B1 F♯2 B2 E3 G♯3 C♯4); play the low B1. Force-quit and reopen the tuner, select each custom in turn, edit one note, then delete it. | Both low strings read their target note within ±5 cents in Auto and manual modes. The customs appear in the menu and survive relaunch; an edit updates the target; deleting the active custom falls back to Standard; a new import still shows standard tuning. | Either low string reads an octave high or fails to register, a valid six-note tuning is rejected, definitions or the active choice are lost on relaunch, delete leaves a dead entry, or the tuner crashes. | |
| U12 | Open a tab with **Capo 2**, tap **Tune this tab**, and play the low string. Check the target notes and string buttons, then tap **Tune open strings**; confirm the tab still says Capo 2. Tap **Tune at capo 2**, then **Remove capo from this tab**. | The tuner is Standard-only with no tuning menu, and the capo 2 targets read F♯2 · B2 · E3 · A3 · C♯4 · F♯4; the low string reads F♯2. **Tune open strings** changes the targets to E2 · A2 · D3 · G3 · B3 · E4 without rebuilding the tab; **Tune at capo 2** returns to F♯2 targets; **Remove capo from this tab** rebuilds the result at no capo and leaves the tuner on open strings. The custom tuner selection is unchanged after closing. | A custom tuning or tuning menu appears, the targets stay at open-string pitches, tuning open strings silently changes the tab, tune-at-capo does not restore the capo targets, remove-capo does not update the result, or the paths leave the tuner and tab disagreeing. | |

## 13. Sideload install and update (P1)

The free-account app is installed and updated by SideStore from the source in
[UPDATES.md](UPDATES.md). Use a build published by **Sideload IPA + appcast**.

| ID | Steps | Pass criteria | Fail criteria | Result |
| --- | --- | --- | --- | --- |
| D1 | Add the source in SideStore, install Audio to Tab, and launch it. Note the version or release build number. | SideStore downloads the versioned IPA, signs it with the Apple ID and installs; the app launches and the microphone, recording and tuner work. | The source is rejected, the download or signing fails, or the app crashes on launch. | |
| D2 | Push a change to `main`, wait for the sideload workflow to pass, then open Audio to Tab before refreshing. | Home shows **SIDELOAD BUILD** with the installed version and build, and an orange **Update available** line that names the published build. After SideStore refreshes, the line reads as the newest build. | No version line, a stale installed build, an update warning when the source has no newer build, or a warning in the TestFlight build. | |
| D3 | Update to a fresh sideload build, note the days left on Home, then set the device date 5 days ahead (Settings ▸ General ▸ Date & Time, turn off Set Automatically) and reopen the app. Restore the date after the check. | The signature line counts down, turns orange at 2 days or less, and the SideStore button (**Refresh in SideStore**, or **Open SideStore** when the source cannot be read or names no valid IPA link) opens SideStore; after the date is restored, the count returns. With 4 or more days, the line stays grey. | No signature line on a sideload install, a warning at 4 or more days, a wrong day count, or a button that does not open SideStore. | |
| D4 | With an update available and at least one saved tab on Home, tap **Update in SideStore** (or **Refresh in SideStore** for a signature warning on a current build), finish the install in SideStore, and relaunch. | SideStore installs over the same bundle ID and starts the install from the button; the app opens, Recent still lists every saved tab with its audio playable, and for a signature warning the signature line resets to a fresh count with the warning cleared. | A second copy of the app is installed, a saved tab or its audio is missing, the button opens SideStore without starting the install, the same-build install is refused as already installed, or the warning does not clear after the refresh. | |

## 14. Sign-off

| Gate | Required rows | Result | Owner | Notes / bug links |
| --- | --- | --- | --- | --- |
| TestFlight install and upgrade | T1–T7 | | | |
| Recording | R1–R8 | | | |
| Eight-minute import | I1–I6 | | | |
| Link import | L1–L8 | | | |
| Share from Files and Voice Memos | E1–E8 (E3 P1) | | | |
| Tab synth | B1–B6 | | | |
| Original playback | O1–O5 | | | |
| Source switching | S1–S9 | | | |
| Community sheets | C1–C6 | | | |
| Song recognition | N1–N7 (N4 is P0) | | | |
| Guitar tuner | U1–U12 | | | |
| Sideload install and update | D1–D3 | | | |
| Route changes | A1–A9 | | | |
| Regression | X1–X5 | | | |

Release decision: **Go / No-go**.

Go requires every P0 row to be `P`, except T4 on a first build may be `N/A`; no open
crash, hang over 120 seconds, lost or duplicated audio, silent running transport, or
microphone left open; and every P1 row documented with an owner. Any `B` or `F` on a P0
row is No-go. Record the build, device, iOS version, tester, date, and evidence folder
above before signing this gate.

## Evidence log

Before testing, add one row for every P0 test ID, then add rows for every P1 Fail or
Blocked result. Use the test ID exactly as it appears above. A missing P0 row is
incomplete, not a Pass.

| Row ID | Result | Notes / observed behavior | Evidence path or bug link |
| --- | --- | --- | --- |
| e.g. R4 | P | tab reached in 38 s | evidence/R4-20261206.mov |
