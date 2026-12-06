# Community sheets

The community screen is backed by the **public CloudKit database**. A user can
browse public sheets without a custom account; publishing requires an iCloud
account. No server or API key is involved.

## What is published

A community record contains only:

- title and optional display name
- printable tab text built by `CommunityPayload` (title, tuning, settings and the rendered systems; the local dropped-note audit is excluded)
- capo, transpose, maximum fret and voice
- note count and creation date
- the CloudKit record's creator identity (managed by CloudKit)

Source audio, raw note events, the local library folder and the original
recording are never part of the record. The upload form says this explicitly
and asks the user to publish only tabs they have the right to share.

## Apple Developer setup

The app target declares these entitlements in `Config/AudioToTab.entitlements`
and `project.yml`:

```xml
<key>com.apple.developer.icloud-container-identifiers</key>
<array>
    <string>iCloud.com.oliverdoesshid.audiototab</string>
</array>
<key>com.apple.developer.icloud-services</key>
<array>
    <string>CloudKit</string>
</array>
```

In the Apple Developer portal:

1. Create an iCloud container named `iCloud.com.oliverdoesshid.audiototab`, or
   change the identifier in both files and `CommunityService.containerIdentifier`.
2. Add the **iCloud** capability to the app App ID and assign that container.
3. Regenerate provisioning profiles. The share extension does not need iCloud.
4. In Xcode, confirm the app target's **Signing & Capabilities** includes the
   same container. The extension keeps only App Groups.

## CloudKit schema

The first development upload creates the `CommunityTab` record type. In
**CloudKit Dashboard → Schema → Public Data** confirm these fields:

| Field | Type |
| --- | --- |
| `title` | String |
| `author` | String |
| `tabText` | String |
| `createdAt` | Date/Time |
| `capo` | Int64 |
| `transpose` | Int64 |
| `maxFret` | Int64 |
| `voice` | String |
| `noteCount` | Int64 |
| `schemaVersion` | Int64 (currently `2`) |

Public database security roles:

- **World**: read.
- **Authenticated**: create only. Do not grant write/update/delete for the current build; it has no edit or delete path.

The app asks CloudKit to sort newest first with a `createdAt` sort descriptor. In
**CloudKit Dashboard → Schema → Indexes**, make `createdAt` queryable and sortable;
without that index CloudKit rejects the community fetch. The client still keeps its
local sort as a stable presentation guard. Each request returns up to 60 records and
the feed exposes **Load more** until CloudKit's cursor is exhausted.

The public schema is shared by every install. Before TestFlight, deploy the
development schema to **Production** in CloudKit Dashboard. A TestFlight build
uses production CloudKit; if the schema is only in development, uploads fail
with a CloudKit error even though the same build works from Xcode.

The app privacy manifest declares `OtherUserContent`, linked to the user, for app
functionality and not tracking. That matches the public record and its CloudKit
creator identity.

## Moderation

This build has no in-app report or delete path. The upload confirmation says the post
cannot be undone in the app. For a public TestFlight, remove unwanted records in
**CloudKit Dashboard → Public Data → CommunityTab**, and add a report/delete path
before treating the feed as a generally available UGC surface.

Schema 2 is the clean payload. Schema 1 records (which contained the local
`TabDocument.ascii` audit) are intentionally rejected by the client and must be
deleted from the development dashboard before testing, or left invisible in
production. The field type does not need to be recreated; only new records use
version 2.

## Device test

1. Sign in to iCloud on the device.
2. Finish or open a tab and choose **Share to community**.
3. Verify the confirmation says audio and note events are not uploaded.
4. Share the sheet; the community list should show it after refresh.
5. On a second iCloud account/device, open **Community**, read the sheet, and
   verify the audio is not available.
6. Sign out of iCloud and confirm the upload form reports that iCloud is
   required instead of silently failing.

The device checklist covers these cases in `docs/DEVICE-SMOKE.md`.
