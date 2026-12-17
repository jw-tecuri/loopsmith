#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p test-media
stage=$(mktemp -d test-media/.clips.XXXXXX)
trap 'rm -rf "$stage"' EXIT
rate=30
seconds=6
swift scripts/render-qa-counters.swift "$stage" "$rate" "$((rate * seconds))"
ffmpeg -hide_banner -loglevel error -f lavfi \
  -i "testsrc2=size=960x540:rate=$rate:duration=$seconds" \
  -framerate "$rate" -i "$stage/frame-%03d.png" -filter_complex '[0:v][1:v]overlay=shortest=1' \
  -c:v libx264 -pix_fmt yuv420p "$stage/landscape.mp4"
ffmpeg -hide_banner -loglevel error -display_rotation:v:0 90 \
  -i "$stage/landscape.mp4" -c copy "$stage/portrait.mp4"
# Video starting 1.5 s after the audio, remuxed through a transport stream as ffmpeg often is: the MP4
# gets an empty edit before the first frame (a lead-in, about 1.52 s after the transport-stream offset).
ffmpeg -hide_banner -loglevel error -itsoffset 1.5 -i "$stage/landscape.mp4" \
  -f lavfi -i 'sine=frequency=440:duration=7.5' -map 0:v -map 1:a -c:v copy -c:a aac \
  -f mpegts "$stage/lead-in.ts"
ffmpeg -hide_banner -loglevel error -i "$stage/lead-in.ts" -c copy "$stage/lead-in.mp4"
mv "$stage/landscape.mp4" "$stage/portrait.mp4" "$stage/lead-in.mp4" test-media/
printf 'Generated landscape, rotation-tagged portrait, and lead-in clips in test-media/\n'
