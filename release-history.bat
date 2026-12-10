@echo off
setlocal
title Seemless Release History
rem Read-only: this file only prints text. It changes no files, branches or releases.

:menu
cls
echo ==========================================================
echo                   SEEMLESS RELEASE HISTORY
echo ==========================================================
echo.
echo   1  Version 1.0.0   (2026-12-07)  Android
echo   2  Version 2.0.0   (2026-12-08)  Android
echo   3  Version 1.1.0   (2026-12-08)  Android, Windows, Linux
echo   4  Version 1.2.0   (2026-12-10)  Android, Windows, Linux
echo   5  Version 1.2.1   (2026-12-10)  Android, Windows, Linux
echo   6  What changed:   1.0.0 to 2.0.0
echo   7  What changed:   2.0.0 to 1.1.0
echo   8  What changed:   1.1.0 to 1.2.0
echo   9  What changed:   1.2.0 to 1.2.1
echo   Q  Quit
echo.
choice /c 123456789Q /n /m "Choose: "
if errorlevel 10 goto end
if errorlevel 9 goto d120to121
if errorlevel 8 goto d11to12
if errorlevel 7 goto d20to11
if errorlevel 6 goto d10to20
if errorlevel 5 goto v121
if errorlevel 4 goto v120
if errorlevel 3 goto v110
if errorlevel 2 goto v200
if errorlevel 1 goto v100
goto menu

:v100
cls
echo VERSION 1.0.0  -  first release  -  Android
echo Source commit 94e064c (branch release/1.0.0). APK: original CI build, debug key.
echo.
echo INTRODUCED
echo   - Section loop engine: finds a section A to B inside a song that repeats
echo     smoothly. Up to three recommendations with score and explanation.
echo   - Sample-accurate loop playback with two decoders and an adaptive crossfade.
echo     The intro plays once; turning the loop off plays the song to its end.
echo   - Manual loop editor, permanent loop memory, library-wide loop scan.
echo   - Lyrics (synced, right-to-left), library, artwork, skip-aware shuffle,
echo     skip statistics, playlists and queue, Android Auto.
echo.
echo FORMATS   FLAC, WAV, AIFF, MP3, AAC/M4A, Ogg Vorbis, Opus
echo           (ALAC only where the device has a decoder)
echo TESTS     72 JVM + 22 instrumented, all passing
echo LIMITS    No FFmpeg. Analysis limited to 40 minutes.
echo           No real-device battery measurement.
echo.
pause
goto menu

:v120
cls
echo VERSION 1.2.0  -  Android, Windows, Linux
echo Source commit 3f6713a (branch dev/1.2.0). Android APK signed with the release key.
echo Files: APK, MSI, portable ZIP, AppImage, Flatpak (GitHub Release v1.2.0).
echo.
echo   - Smart Loop rebuilt: the longest loop that repeats seamlessly comes first.
echo   - Home: Library sections (Edit to choose) and Recently Added.
echo   - Song modes: Smart Loop, repeat whole song, normal; play this song once.
echo   - AutoMix: beat-matched transitions between songs (off by default).
echo   - Album gain and ReplayGain tags.
echo   - Library order Playlists, Artists, Albums, Songs; Favorite Songs playlist.
echo   - Metadata editor with Undo; song identification.
echo   - Statistics dashboard; achievement medals; themes and artwork accent.
echo   - Linux MPRIS; Windows media keys in the background.
echo.
echo TESTS     134 JVM + 42 instrumented + 53 to 54 desktop checks per platform, all passing
echo LIMITS    No Windows media overlay (SMTC). Tags written for FLAC and MP3 only.
echo           Installs over 1.1.0 (same signing key).
echo.
pause
goto menu

:v121
cls
echo VERSION 1.2.1  -  Android, Windows, Linux
echo Source commit 31551a9 (branch dev/1.2.0). Android APK signed with the release key.
echo Files: APK, MSI, portable ZIP, AppImage, Flatpak (GitHub Release v1.2.1).
echo.
echo   - The Seemless 1.0 loop detector is back: best-scoring seamless section first.
echo   - The infinity progress indicator is removed; the normal progress bar stays.
echo   - Everything else as in 1.2.0.
echo.
echo TESTS     127 JVM + 42 instrumented + 53 to 54 desktop checks per platform, all passing
echo           Installs over 1.2.0 and 1.1.0 (same signing key).
echo.
pause
goto menu

:v200
cls
echo VERSION 2.0.0  -  Android
echo Source commit 7ca3505 (branch backup/2.0.0). APK: original CI build, debug key.
echo.
echo   - Whole-song repetition: the ending blends into the song's own introduction.
echo   - Section loops removed (saved 1.0 loops kept as legacy data, not played).
echo   - Transition analysis: silence and fades, tempo, beats, downbeats and key
echo     at both ends, beat-matched overlaps, rendered verification.
echo   - Transition editor limited to the two ends of the song.
echo   - Fixed: AAC decodes were not repeatable; library follows MediaStore live.
echo.
echo TESTS     77 JVM + 28 instrumented, all passing
echo LIMITS    Transition quality estimated from measurements, not listening.
echo.
pause
goto menu

:v110
cls
echo VERSION 1.1.0  -  Android, Windows, Linux
echo Source commit 71add82 (branch dev/1.1.0). Android APK signed with the release key.
echo Files: APK, MSI, portable ZIP, AppImage, Flatpak (GitHub Release v1.1.0).
echo.
echo   - 1.0 section loops restored; whole-song transitions removed.
echo   - Windows and Linux apps; ALAC on every platform.
echo   - Volume normalisation, equalizer, gapless playback, visualizer.
echo   - Unloopable songs, loopable-only shuffle, loop export and import.
echo   - Smart playlists, favourites, ratings, duplicate finder.
echo   - Recaps, listening calendar, recap card, achievements.
echo   - Last.fm and ListenBrainz scrobbling. New app icon.
echo.
echo TESTS     113 JVM + 40 instrumented + 42 desktop checks per platform, all passing
echo LIMITS    No tag editor. No Windows media session or Linux MPRIS.
echo           Cannot be installed over 1.0.0 or 2.0.0 (different signing key).
echo.
pause
goto menu

:d10to20
cls
echo 1.0.0  TO  2.0.0
echo.
echo CHANGED   Looping became whole-song repetition.
echo REMOVED   Section loop detection and playback.
echo NEW       End-to-beginning transition analysis and editor;
echo           CI recordings of every tested transition.
echo FIXED     Repeatable AAC decoding; live library updates.
echo TESTS     72 to 77 JVM, 22 to 28 instrumented.
echo REMAINED  Android only; no FFmpeg; no battery measurement.
echo.
pause
goto menu

:d20to11
cls
echo 2.0.0  TO  1.1.0
echo.
echo RESTORED  1.0 section loops (A to B), loop editor, library scan.
echo REMOVED   Whole-song transitions.
echo NEW       Windows and Linux apps, ALAC, normalisation, equalizer, gapless,
echo           unloopable songs, loop export/import, smart playlists, favourites,
echo           recaps, calendar, achievements, scrobbling, visualizer, new icon.
echo FIXED     Rescans reset per-song marks; one album shared one cover;
echo           Settings and library search kept old state.
echo TESTS     77 to 113 JVM, 28 to 40 instrumented, plus 42 desktop checks.
echo REMAINED  No tag editor; no SMTC or MPRIS; Android Auto not tried in a car.
echo.
pause
goto menu

:d11to12
cls
echo 1.1.0  TO  1.2.0
echo.
echo CHANGED   Smart Loop: longest seamless loop first, no minimum share of the song;
echo           new Home screen; library order Playlists, Artists, Albums, Songs.
echo NEW       AutoMix, album gain and ReplayGain, metadata editor and identification,
echo           statistics dashboard, medal achievements, themes, visualizer styles,
echo           Linux MPRIS, Windows background media keys.
echo FIXED     AutoMix beat grid and downbeats; looping indicator kept the UI busy.
echo TESTS     113 to 134 JVM, 40 to 42 instrumented, 42 to 54 desktop checks.
echo REMAINED  No SMTC; tags only for FLAC and MP3; Android identification by details only.
echo.
pause
goto menu

:d120to121
cls
echo 1.2.0  TO  1.2.1
echo.
echo CHANGED   Smart Loop uses the 1.0 loop detector again.
echo REMOVED   Infinity progress indicator.
echo FIXED     Desktop: a loop that had just been applied could be lost.
echo.
pause
goto menu

:end
endlocal
