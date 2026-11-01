#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p test-media
ffmpeg -hide_banner -loglevel error -f lavfi \
  -i 'testsrc2=size=960x540:rate=30:duration=6' \
  -c:v libx264 -pix_fmt yuv420p -y test-media/landscape.mp4
ffmpeg -hide_banner -loglevel error -display_rotation:v:0 90 \
  -i test-media/landscape.mp4 -c copy -y test-media/portrait.mp4
printf 'Generated landscape and rotation-tagged portrait clips in test-media/\n'
