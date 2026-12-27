# Milestones

Long-term listening goals (called Achievements before). Rules: `SeemlessCore/History/Milestones.swift`.

- Counted from genuine listens only (see REPLAY.md). The size of the library does not count.
- The date of a milestone is the day its goal was really reached, worked out from the history.
- Once earned it is never taken back or moved. Between iPhones the earlier day is kept.
- Achievements of earlier versions that are no longer goals stay listed as "Earned Earlier".

| Series | Goals |
|---|---|
| Minutes listened | 2,500 · 10,000 · 25,000 · 50,000 · 100,000 · 150,000 · 250,000 |
| Different songs | 250 · 500 · 1,000 · 2,500 · 5,000 · 7,500 · 10,000 |
| Different artists | 50 · 100 · 250 · 500 · 1,000 · 1,500 · 2,000 |
| Albums | 10 · 25 · 50 · 100 · 250 · 500 · 1,000 |
| Albums heard completely | 1 · 10 · 25 · 50 · 100 · 250 · 500 |
| Artists returned to in three months | 5 · 10 · 25 · 50 · 100 · 200 |
| Plays | 1,000 · 2,500 · 5,000 · 10,000 · 20,000 · 50,000 |
| Days with music | 30 · 100 · 365 · 730 · 1,095 |
| Days in a row | 7 · 30 · 100 · 365 |
| Genres | 10 · 25 · 50 |
| Songs with a saved loop | 10 · 50 · 100 · 500 |
| Loop passes | 1,000 · 10,000 |

The goals were chosen without the owner's own history, which is only on the iPhone. They are the `targets` of
`MilestoneSeries`; changing them keeps everything already earned.

Notices can be turned off (Settings › Milestone notices). For compatibility the library file still stores them under
the key `achievements`, and the setting is still `achievementNotices`.

Tests: `MilestoneTests` (core), UI test `testReplayAndMilestones`.
