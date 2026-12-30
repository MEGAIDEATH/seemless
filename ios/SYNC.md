# Sync between the owner's iPhones

Account › Sync keeps the same library on several iPhones through **a folder in iCloud Drive that the user
chooses** on each of them. Code: `SeemlessCore/Sync` (merging, tested on Linux), `Services/SyncService.swift`,
`Features/Account/SyncView.swift`.

## Why not CloudKit

The brief prefers CloudKit with `CKSyncEngine`. It cannot work in the installation used here:

- A CloudKit container and the iCloud entitlement belong to an App ID of a **developer team**, and an app only gets
  them when the provisioning profile it is signed with contains them.
- Seemless is an **unsigned IPA**. SideStore signs it on the iPhone with the user's own Apple Account, under a changed
  bundle identifier, with a profile made for that free account. Such a profile has no container of ours.
- Free ("Personal Team") accounts have no push notifications either
  ([Xcode's message, Apple Developer Forums](https://developer.apple.com/forums/thread/718388)), which `CKSyncEngine`
  needs to hear about changes. That iCloud is also missing for them is what developers report; Apple's
  [capability table](https://developer.apple.com/help/account/reference/supported-capabilities-ios/) is the place
  to check.
- `CKSyncEngine` needs iOS 17; Seemless supports iOS 16.

It would work with: a paid Apple Developer Program membership, an App ID with iCloud (CloudKit) and Push Notifications,
a container such as `iCloud.io.github.megaideath.seemless`, and an IPA signed with that team (TestFlight, ad hoc or
App Store) and not re-signed by SideStore. `SyncEngine` knows nothing about files or the network, so a CloudKit
transport could replace the folder without touching the merging.

**This was concluded from how signing works, not tried on an iPhone.** No CloudKit code is in the app, so nothing
pretends to use it.

## What happens

```
<chosen folder>/Seemless Sync/
  devices/<device>/songs.json, profile.json, artists.json, listens-2026-12.json …
  pictures/<sha-256, 32 digits>.img      (profile picture and pictures chosen for playlists only)
  Songs on <device>.json                 (a readable list of all songs, without pictures; not read by the merge)
```

- The folder is opened with a security-scoped bookmark: no entitlement is needed, and iCloud Drive does the
  transport. It is the user's private iCloud Drive. A folder shared with other people is refused until the user
  confirms.
- A device writes only in its own folder, and only documents that changed. Pictures are named after their content.
- Sync runs when the app opens or goes to the background, about 20 seconds after a change, every five minutes while the
  app is open, and with Sync Now. **iCloud Drive decides when files travel**; the page says so and shows files still
  waiting to upload.
- While the app is closed nothing is synchronized (iOS gives a side-loaded app no reliable background time for it).

## What is synchronized

Profile name and picture, settings, playlists (name, description, picture, order, favourite), smart playlists, favourites
and ratings, followed artists, Rotation and For You choices, listens, play counts, milestones, song information with
edits and original dates, artist information, saved loops and chosen loops.

Not synchronized: **music files**, Last.fm/ListenBrainz sign-ins and the Apify token (Keychain), music folders, the queue,
downloads, online permissions, shuffle and repeat. Replays and statistics are worked out on each iPhone from the merged
listens; loop detection results are worked out again.

## Merging

| Case | Rule |
|---|---|
| Same song on both | Same fingerprint, same file, or same recording on the same album. Ids may differ; every document names songs by a shared key. |
| Song only on the other iPhone | Added as **"Not on this iPhone"**, never playable, until its music is imported (it then keeps its place in playlists, its loops and history). |
| Changed on one | The change is taken. |
| Changed on both without knowing of each other | Playlists: songs added on either side are kept, songs removed on either side go. Anything else: the later change wins, and the page lists it under "Changed on Both iPhones". |
| Edited song information | Field by field; hand edits win over found information. |
| Deleted | Remembered as a deletion, so an iPhone that was offline cannot bring it back. Music on the other iPhone is never deleted by it: the song stays there. |
| Listens | Separate events with their device, each kept once. Clearing the history clears listens before that moment on both. |
| Play counts, milestones | The larger count; the earlier day. |
| Most things missing at once (a new or restored library) | Nothing is published; the user is asked whether to bring them back or delete them everywhere. |
| Wrong clock | A device always writes a time later than any it has seen. |
| File from a newer Seemless | Refused with a message; nothing is changed. |

Before the first sync the library is copied to `library-before-sync.json` and `history-before-sync.json`.
`sync.json` beside the library holds what the device remembers (versions, folder, last success). It is not in
backups. If the whole iPhone is restored to another one, that one starts as a new device.

## Different Apple Accounts

The folder cannot be used. Use Account › Export My Seemless Profile (with a password if wanted) and import it on the
other iPhone, or share single playlists. Nothing is ever sent to another account by itself.

## Tests

| What | Kind |
|---|---|
| Merging: 18 cases, among them concurrent playlist changes, deletions, three devices, a wrong clock, 3,000 songs | Core (`SyncTests`) |
| Folder: own documents only, unchanged ones not written, unreadable devices left out, files not downloaded yet | Core (`SyncFolderTests`) |
| Two libraries through a folder on disk, with real files | App, Simulator (`PersonalAppTests`) |
| **iCloud Drive between two iPhones** | **Not tested** |

## Pictures of songs (since 2026-12-29)

The user decided that song pictures are not uploaded: they took most of the time and space. `song/<key>/artwork` entries are no
longer written, and ones an earlier version noted are forgotten without being published as deleted, so an iPhone with an older
Seemless keeps its pictures. Pictures no document names any more are removed from the folder after a sync without problems.

`ArtworkFinder` gets missing pictures after a sync (switch in Account › Sync) or on request: one lookup per album
(`MissingArtwork`), first by Apple's song number, which travels with the song's information, then by artist and album, then, with
Online Artwork on, from the Cover Art Archive. An album nobody knows is asked for again after two weeks. A picture the user
chose for a song by hand stays on that iPhone only. A song marked as broken is a matter of that iPhone's file and is not synchronized.
