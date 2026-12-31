# Replay, Rotation and shared recaps

Everything here is worked out on the iPhone from the recorded listens. Nothing is sent anywhere.

## What counts

A **genuine listen**: at least 30 seconds or half of the song, not skipped, and not a repetition made by a loop. Each
stored listen counts once.

## Replay

A collection for each month (from five genuine listens) and each year (from 25), newest first, in Account › Replay.
Songs are ranked by

    plays + 0.5 × completed plays + 0.75 × sessions + 0.5 × min(minutes heard ÷ 3.5, 1.5 × plays)

A session is an occasion: more than 30 minutes without music starts a new one. So a song returned to on many days ranks
above one left on repeat for an evening. Artists and albums get the points of their songs. Ties: more plays, more time,
then the name.

A finished month or year is stored and stays as it was, also when songs are removed later. It is made again only when
more listens for it turn up (from a backup or the other iPhone). `Replays.algorithm` is raised when the ranking changes.

## Rotation

One playlist of up to 40 songs. The owner decided on 29 Dec 2026 that **only three things count** (rules 3, `Rotation.score`):
similar artists (0.4), similar genre (0.35) and tempo (0.25). They are compared with what is listened to now. How often a song
was played and whether it is a favourite count for nothing, neither for nor against it.

- **Songs that are not in the library** take about half of the places (`MissingSong`). They sit between the library's songs,
  carry a mark, are skipped in playback and are never shown as playable; a tap plays Apple's preview. Those that came up are kept in
  **Missing Songs** (`WantedSong`) with the day they first appeared, and are ticked off when the song arrives in the library.
  This needs Online Discovery; without it, Rotation has library songs only.
- Songs follow each other by tempo, and no artist comes twice in a row where that is possible.
- An update replaces at most a third. A song stays 21 days at most and then rests 14 days.
- "Remove from Rotation" is remembered; it can be undone for all songs in Rotation's menu.
- Fewer than five suitable songs: no Rotation is shown.

## Sharing

Replays, Recap periods and all-time statistics are shared as a **picture** (1080 × 1350, `ShareCard`) or as a Seemless file
with the figures. The person receiving the file sees the figures; they are never added to their own history. Shares
hold totals and top lists, never single listens.

## Tests

`ReplayTests`, `RotationTests` (core), `PersonalAppTests.testEveryKindHasAPicture` (Simulator), UI tests
`testReplayAndMilestones` and `testRotationOpensAndPlays`.

## Mixes (since 2026-12-29)

- `SeemlessMix` (core): Favorites, Chill, New Music, Energy, Late Night, Winter, Spring, Summer, Fall, made from the user's own songs by tempo,
  loudness, genre, year of release and season. A mix needs enough suitable songs, else it is not shown. At most a part changes each day.
- `Rotation.more`: further Rotations under the same three rules, by tempo (fast, slow) and by genre (up to three).
- `MixShelf`: ten places. A mix not opened on three days on which Seemless was used makes room for one that rested; it can be brought back
  in For You. Saved mixes always stay.
- Saving makes a playlist with `Playlist.mix`. It is updated with the mix; songs the user added stay, songs the user removed do not come back.
  "Stop Updating" makes it an ordinary playlist.
- Covers are drawn by `MixCoverArt` (no picture files): every mix is a world of its own, Rotations have a ring. `Place` says where it stands.
