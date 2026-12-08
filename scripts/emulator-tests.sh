#!/usr/bin/env bash
# Runs inside the Android emulator job: instrumented tests, smoke test, performance sampling.
set -x
mkdir -p ci-out/logs ci-out/shots
PKG=com.seemless.app
adb wait-for-device
adb shell settings put global window_animation_scale 0
# Real files in shared storage so the app's MediaStore scan sees them (used by the UI tour test).
adb shell mkdir -p /sdcard/Music/SeemlessFixtures
for f in song.flac song.mp3 song.ogg song.m4a song_24_96.flac song.opus t_pop_fade_out.flac; do adb push app/src/androidTest/fixtures/$f /sdcard/Music/SeemlessFixtures/$f; done
adb push app/src/androidTest/fixtures/song.lrc /sdcard/Music/SeemlessFixtures/song.lrc
adb shell content call --uri content://media --method scan_volume --arg external_primary || true
# wait until MediaStore has indexed the fixtures (the UI tour expects them in the library)
for i in $(seq 1 30); do
  n=$(adb shell content query --uri content://media/external/audio/media --projection _display_name 2>/dev/null | grep -c "SeemlessFixtures\|song\." || true)
  [ "${n:-0}" -ge 6 ] && break
  sleep 2
done
echo "MediaStore audio rows visible: ${n:-0}"
adb shell content query --uri content://media/external/audio/media --projection _display_name 2>&1 | head -5

./gradlew --no-daemon --stacktrace :app:connectedDebugAndroidTest > ci-out/logs/connected-tests.log 2>&1
echo $? > ci-out/logs/connected-tests.exit
cp -r app/build/outputs/androidTest-results ci-out/androidTest-results 2>/dev/null || true
cp -r app/build/reports/androidTests ci-out/androidTest-report 2>/dev/null || true
adb logcat -d -s SeemlessPerf:I > ci-out/logs/perf-from-tests.log || true

# The Gradle task uninstalls the app afterwards, deleting screenshots; run the UI tour again
# directly so its screenshots can be pulled.
adb install -r -g app/build/outputs/apk/debug/app-debug.apk
adb install -r -g app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
adb logcat -c
adb shell am instrument -w -r -e class com.seemless.app.UiTourTest $PKG.test/androidx.test.runner.AndroidJUnitRunner > ci-out/logs/ui-tour.log 2>&1
adb logcat -d -s SeemlessPerf:I > ci-out/logs/ui-tour-logcat.log || true
adb pull /sdcard/Android/data/$PKG/files/shots ci-out/shots/ || true

# Render the full-song transitions through the real decoders again and keep them for listening
# (the Gradle run above uninstalled the app and with it its files).
adb shell am instrument -w -r -e class com.seemless.app.TransitionPipelineTest#joinsThroughRealDecodersAreContinuousAndTheSongPlaysOn \
  $PKG.test/androidx.test.runner.AndroidJUnitRunner > ci-out/logs/transition-clips.log 2>&1
mkdir -p ci-out/transitions
adb pull /sdcard/Android/data/$PKG/files/transitions ci-out/transitions-wav/ || true
for w in $(find ci-out/transitions-wav -name '*.wav'); do
  ffmpeg -hide_banner -loglevel error -y -i "$w" -c:a libmp3lame -b:a 192k "ci-out/transitions/$(basename "${w%.wav}").mp3"
done
cp ci-out/transitions-wav/*/*.txt ci-out/transitions/ 2>/dev/null || cp ci-out/transitions-wav/*.txt ci-out/transitions/ 2>/dev/null || true
rm -rf ci-out/transitions-wav

# Smoke test of the real APK: fresh install, cold start time, memory, crash buffer.
adb uninstall $PKG || true
adb install -r app/build/outputs/apk/debug/app-debug.apk
adb shell pm grant $PKG android.permission.READ_MEDIA_AUDIO || true
adb shell pm grant $PKG android.permission.POST_NOTIFICATIONS || true
adb logcat -c
for i in 1 2 3; do
  adb shell am force-stop $PKG
  sleep 1
  adb shell am start -W -n $PKG/.MainActivity >> ci-out/logs/cold-start.log
done
sleep 6
adb exec-out screencap -p > ci-out/shots/smoke-launch.png
adb shell pidof $PKG > ci-out/logs/smoke-pid.txt || echo "NOT RUNNING" > ci-out/logs/smoke-pid.txt
adb shell dumpsys meminfo $PKG > ci-out/logs/meminfo-idle.txt
adb shell top -b -n 1 -p "$(adb shell pidof $PKG)" > ci-out/logs/top-idle.txt || true
adb logcat -d -b crash > ci-out/logs/crash-buffer.log
adb logcat -d > ci-out/logs/logcat-smoke.log
exit 0
