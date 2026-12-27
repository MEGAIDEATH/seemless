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

One playlist of up to 40 songs that follows current listening: songs of now and favourites, songs worth hearing again,
and songs never played by artists you listen to or follow, or added in the last 30 days. Skips, dislikes and excluded songs or artists count against a song.
The same library, history and day always give the same songs.

- Updated after five more genuine listens on a new day, 25 on the same day, or a week. An update replaces at most a third.
- A song stays 21 days at most and then rests 14 days.
- "Remove from Rotation" is remembered; it can be undone for all songs in Rotation's menu.
- Fewer than five suitable songs: no Rotation is shown.

## Sharing

Replays, Recap periods and all-time statistics are shared as a **picture** (1080 × 1350, `ShareCard`) or as a Seemless file
with the figures. The person receiving the file sees the figures; they are never added to their own history. Shares
hold totals and top lists, never single listens.

## Tests

`ReplayTests`, `RotationTests` (core), `PersonalAppTests.testEveryKindHasAPicture` (Simulator), UI tests
`testReplayAndMilestones` and `testRotationOpensAndPlays`.
