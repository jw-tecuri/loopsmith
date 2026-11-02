#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p test-media
ffmpeg -hide_banner -loglevel error -f lavfi \
  -i 'testsrc2=size=960x540:rate=30:duration=6' \
  -c:v libx264 -pix_fmt yuv420p -y test-media/landscape.mp4
ffmpeg -hide_banner -loglevel error -display_rotation:v:0 90 \
  -i test-media/landscape.mp4 -c copy -y test-media/portrait.mp4
# Video starting 1.5 s after the audio, remuxed through a transport stream as ffmpeg often is: the MP4
# gets an empty edit before the first frame (a lead-in, about 1.52 s after the transport-stream offset).
ffmpeg -hide_banner -loglevel error -itsoffset 1.5 -i test-media/landscape.mp4 \
  -f lavfi -i 'sine=frequency=440:duration=7.5' -map 0:v -map 1:a -c:v copy -c:a aac \
  -f mpegts -y test-media/lead-in.ts
ffmpeg -hide_banner -loglevel error -i test-media/lead-in.ts -c copy -y test-media/lead-in.mp4
rm test-media/lead-in.ts
printf 'Generated landscape, rotation-tagged portrait, and lead-in clips in test-media/\n'
