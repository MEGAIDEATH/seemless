#!/usr/bin/env bash
# Encodes the generated WAV fixtures into every format Seemless must decode.
set -euo pipefail
D="${1:-app/src/androidTest/fixtures}"
cd "$D"
LYR=$'[00:01.00]Embedded synced line\n[00:05.00]Second embedded line'
q() { ffmpeg -hide_banner -loglevel error -y "$@"; }
q -i song.wav -c:a flac -metadata title="Fixture Song" -metadata artist="Seemless Tests" -metadata album="Fixture Album" \
  -metadata album_artist="Seemless Tests" -metadata track=1 -metadata date=2026 -metadata genre=Electronic -metadata LYRICS="$LYR" song.flac
q -i song.wav -af aresample=96000 -c:a flac -sample_fmt s32 -bits_per_raw_sample 24 -metadata title="Fixture Song (Hi-Res)" -metadata artist="Seemless Tests" song_24_96.flac
q -i song.wav -c:a libmp3lame -b:a 192k -id3v2_version 3 -metadata title="Fixture Song MP3" -metadata artist="Seemless Tests" -metadata album="Fixture Album" song.mp3
q -i song.wav -c:a libvorbis -q:a 5 -metadata title="Fixture Song Vorbis" song.ogg
q -i song.wav -c:a libopus -b:a 128k -metadata title="Fixture Song Opus" song.opus
q -i song.wav -c:a aac -b:a 192k -metadata title="Fixture Song AAC" song.m4a
q -i song.wav -c:a pcm_s16be song.aiff
q -i song.wav -c:a pcm_s24le song_24.wav
q -i song.wav -c:a pcm_f32le song_f32.wav
q -i nonrepeating.wav -c:a flac nonrepeating.flac
q -i short.wav -c:a flac short.flac
# full-song transition songs: one song in every format, and every structure in some format
P=t_pop_fade_out
q -i $P.wav -c:a flac $P.flac
q -i $P.wav -c:a libmp3lame -b:a 192k $P.mp3
q -i $P.wav -c:a aac -b:a 192k $P.m4a
q -i $P.wav -c:a libvorbis -q:a 5 $P.ogg
q -i $P.wav -c:a libopus -b:a 128k $P.opus
q -i t_ballad_final_chord.wav -c:a libmp3lame -b:a 192k t_ballad_final_chord.mp3
q -i t_drum_bookends.wav -c:a aac -b:a 192k t_drum_bookends.m4a
q -i t_melodic_ending.wav -c:a libvorbis -q:a 5 t_melodic_ending.ogg
q -i t_silent_edges_hard_stop.wav -c:a libopus -b:a 128k t_silent_edges_hard_stop.opus
q -i t_tempo_key_clash.wav -c:a flac t_tempo_key_clash.flac
q -i t_spoken_ending.wav -c:a libmp3lame -b:a 192k t_spoken_ending.mp3
# keep only WAVs that are tested as WAV
for w in t_ballad_final_chord t_drum_bookends t_melodic_ending t_silent_edges_hard_stop t_tempo_key_clash t_spoken_ending short; do rm -f $w.wav; done
head -c 300000 /dev/urandom > corrupt.mp3
head -c 120000 song.flac > truncated.flac
rm -f nonrepeating.wav
ls -la
