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
# Apple Lossless (ALAC) in M4A: 16/24-bit, 44.1-96 kHz, mono/stereo/5.1, tags, cover art, lyrics, a long file
q -f lavfi -i "color=c=0xD42A7A:s=320x320" -frames:v 1 cover.png
q -i song.wav -i cover.png -map 0:a -map 1:v -c:a alac -c:v png -disposition:v attached_pic \
  -metadata title="Fixture ALAC Song" -metadata artist="Seemless Tests" -metadata album="ALAC Album" -metadata album_artist="Seemless Tests" \
  -metadata track=3 -metadata date=2026 -metadata genre=Electronic -metadata lyrics="$LYR" song_alac.m4a
q -i song.wav -af aresample=96000 -c:a alac -sample_fmt s32p -bits_per_raw_sample 24 -metadata title="ALAC 24/96" song_alac_24_96.m4a
q -i song.wav -ac 1 -ar 22050 -c:a alac -metadata title="ALAC mono" song_alac_mono.m4a
q -f lavfi -i "aevalsrc='0.3*sin(2*PI*100*t)|0.3*sin(2*PI*200*t)|0.3*sin(2*PI*300*t)|0.2*sin(2*PI*50*t)|0.3*sin(2*PI*500*t)|0.3*sin(2*PI*600*t):c=5.1':s=48000:d=8" -c:a alac -sample_fmt s32p -bits_per_raw_sample 24 song_alac_51.m4a
q -stream_loop 2 -i song.wav -t 190 -c:a alac -metadata title="ALAC long" song_alac_long.m4a
# the same music 10 dB quieter (normalisation must bring both to the same loudness)
q -i song.wav -af volume=-10dB -c:a flac song_quiet.flac
# three songs of one album: two with different embedded covers, one without (artwork must stay per track)
q -f lavfi -i "color=c=0x1E6FD9:s=300x300" -frames:v 1 cover_blue.png
q -f lavfi -i "color=c=0x2FB344:s=300x300" -frames:v 1 cover_green.png
for x in "a blue 1" "b green 2"; do set -- $x
  q -i short.wav -i cover_$2.png -map 0:a -map 1:v -c:a flac -c:v png -disposition:v attached_pic \
    -metadata title="Cover $1" -metadata artist="Art Tests" -metadata album="Two Covers" -metadata album_artist="Art Tests" -metadata track=$3 art_$1.flac
done
q -i short.wav -c:a flac -metadata title="Cover none" -metadata artist="Art Tests" -metadata album="Two Covers" -metadata album_artist="Art Tests" -metadata track=3 art_none.flac
rm -f cover_blue.png cover_green.png
# keep only WAVs that are tested as WAV
rm -f short.wav
head -c 300000 /dev/urandom > corrupt.mp3
head -c 120000 song.flac > truncated.flac
rm -f nonrepeating.wav cover.png
ls -la
