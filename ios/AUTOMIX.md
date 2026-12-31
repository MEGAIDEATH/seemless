# AutoMix (iOS)

**Since the evening of 29 Dec 2026** the style Automatic uses `LiveMix`, the engine first tried in AutoMix Lab (described below),
because the owner found it better. `SoundAnalysisService.liveMix` renders the mix in the background as soon as the next song is known;
`PlaybackChain` plays the finished piece at the exact sample. If it is not ready in time, the songs follow each other without a gap.
Seeking cancels it. The same song repeated is mixed into itself. The older planner below is used for the style Crossfade.

How Seemless joins two songs when AutoMix is on, and what came from the project
[VertexSelection/automix-engine](https://github.com/VertexSelection/automix-engine).

## What a transition does now (analysis version 2)

1. **Analysis** (`MixAnalyzer.analyze`, once per file, in the background queue of
   `SoundAnalysisService`): tempo, beat grid, downbeats, key, per-bar loudness, bass share and
   busyness, as before (parity with Android). New in version 2:
   - **Where somebody sings, estimated per bar** (`VoiceRange`): energy in the voice range
     (300 Hz–3.4 kHz) in 10 ms blocks, how much of it sits in the middle of the stereo picture,
     and how much it moves at syllable speed away from the beat grid (so drum hits do not count).
     Scaled to the song's own quiet and busy bars. This is an **estimate**, not a vocal detector,
     and no stems are separated.
   - **Phrase starts** (`PhraseFinder.phase`): the bar offset (0–7) where the song changes most,
     in loudness, bass and the voice estimate, with a confidence. A song that never changes makes
     no claim.
   - **Beat drift at the start and end** (`PhraseFinder.drift`): the median shift of the first and
     last 48 beats against the fitted grid and how much they scatter.
   Older analyses (version 1) are recomputed when a song is next prepared; until then the
   new fields are absent and the planner still works without them.
2. **Planning** (`TransitionPlanner.plan`, used by `PlayerController.planMix`): the shared
   planner (`MixPlanner.plan`, unchanged, parity with Android) still decides *whether* to mix and
   in which style, honouring every user setting (style, same-album gapless, loops). For a
   beat-matched mix the new planner then chooses *where*:
   - candidates: the ending song leaves on a phrase start (or the half-phrase), the next song comes
     in on one of its first phrases, over 4, 8 or 16 bars; at least half of the ending song is
     always heard;
   - score: singing over singing in the middle of the overlap (the heaviest penalty), music given
     up after the overlap, being off a phrase (weighted by the phrase confidence), the next song's
     first full section arriving as the overlap ends, length preference. Deterministic.
   - **Tempo**: a gap up to 2.5 % is taken by the ending song alone (as before). Larger gaps, up
     to 10 %, are shared: both songs meet in the middle (each moves by about half), which the older
     planner refused above its stretch limit.
   - **Drifting beats** (live recordings, rubato): if the beats at the end or start scatter by more
     than a tenth of a beat, beat-matching is refused and a crossfade is used, with a reason
     ("The beat of the ending song is not steady at its end"). A steady grid that is merely offset
     is followed.
   - The bass exchange happens only when both songs actually have bass there.
3. **Rendering** (`MixTransition`, `PlaybackChain`):
   - **Lead**: when the ending song has to change tempo, it does so gradually over the two bars
     before the overlap (linear speed ramp, steered to the exact position so it never drifts off the
     grid) instead of jumping at the start of the overlap.
   - **Overlap**: both songs at the common tempo, equal-power curves, bass exchange at the middle.
   - **Return**: when the next song was bent, it glides back to its own tempo over 6.5 s after the
     overlap, then plays on from its source **sample-exactly** (what the stretcher had read ahead is
     played out first, so there is no seam and nothing is skipped or repeated).
   - The shown position and the lyrics follow the stretched song during all three phases.
   - With no tempo change everything renders bit for bit as before (the Android parity test of the
     rendered transition is unchanged and passes).

## The new engine (`LiveMix`), first tried in AutoMix Lab

Asked for by the owner on 29 Dec 2026, to be tested in a **separate app**. Seemless does not use it yet; everything above still
describes Seemless.

**AutoMix Lab** (`AutoMixLab/`, bundle `io.github.megaideath.automixlab`, own IPA in the CI results): choose songs from Files,
make the mix, hear only the transition, once by the new engine and once by today's, with a picture of who plays what, the
reasons and the measured checks. "Copy Details" gives a text to send when a mix sounds wrong. It has no network code.

1. **Plan** (`LiveMixPlanner`): one of four ways. *Matched* (one beat, 4 to 16 bars, both tempos meeting in the middle, also at half or
   double time), *blend*, *echo out*, or *gapless*. Like Apple Music's AutoMix as Apple describes it, albums in order are
   not mixed, nor songs that do not go together. Songs whose tempo moves are measured again just where the mix is (`LiveMix.analyse`).
2. **Beats found by ear** (`Attacks`): the next song is moved until its drums fall on those of the ending one, and the rest is
   measured. If the music does not say clearly, nothing is moved and nothing is claimed.
3. **Four roles** (`SoundRoles`): drums, bass, voice/lead and the rest, separated by signal processing (median filters
   over time and frequency, and what sits in the middle of the stereo picture). An **estimate**, not a trained model; added
   up again they are the recording.
4. **Hand-over** (`Script`): the bass changes hands at one beat; the ending voice finishes its line, the next voice waits until
   then; drums and the rest cross in between.
5. **One level** (`Level`) from song to song and a limiter. Then the next song glides back to its own tempo and joins its
   recording at the exact sample.

In Seemless it renders only the transition, ahead of time; the Lab renders the whole mix first.

### The same song again
When a song repeats, the end is not special: `LiveMixPlanner` looks over the second half of the song for the bar that sounds most like the place it goes back to (`alike`), so part of the song may be left out. At least half the song is always played. Only with AutoMix on.

## What was taken from automix-engine, and what was not

automix-engine is a Python project under the **LGPL-2.1**. It uses Rubber Band (GPL or commercial
licence) for time-stretching, Demucs for stem separation (weights' licence unclear) and a CUE-DETR
model for cue points (training data not stated). None of that can ship in an iOS app installed with
SideStore, and Python cannot run in it.

| Idea in automix-engine | In Seemless |
| --- | --- |
| Transitions start on phrase boundaries | **Reimplemented** (own phrase finder) |
| Waiting for a gap in the vocals | **Reimplemented** as a penalty on overlapping singing, using an estimate from the voice's frequency range, not stems |
| Bass handed over from one song to the other | Was already in Seemless; now only when both songs have bass there |
| Tempo returned to the song's own gradually (about 6.5 s) | **Reimplemented** |
| Rejecting beat grids that drift | **Reimplemented** (falls back to a crossfade, with the reason shown) |
| Tempo correction split between both songs | **Implemented** (automix-engine bends only one) |
| Stem separation (Demucs) | **Not ported**: too large and slow for a phone, licence unclear. The new engine separates four roles by signal processing instead |
| Learned cue points (CUE-DETR) | **Not ported**: model and data licence not clear, needs a neural runtime |
| Rubber Band time-stretching | **Not used** (GPL); Seemless keeps its own WSOLA stretcher |
| Rendering whole mixes offline, caching rendered audio | **Not ported**: Seemless renders live, nothing is written to disk |

No code, model or data from automix-engine is in Seemless; only the ideas listed above, written
anew in Swift. Everything runs on the phone; no audio leaves it.

## Limits

- The voice estimate can be fooled by lead instruments in the voice range (a solo violin, a
  saxophone) and misses singing panned to the sides.
- Phrase detection assumes 8-bar phrases; songs in other structures get a low confidence and are
  then joined on 4-bar boundaries.
- Analysis costs about the same as before (one more pass of filters while decoding).
- **Not yet heard on an iPhone.** Tests use generated songs (see `TransitionPlannerTests`).
