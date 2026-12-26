#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later
set -eu
umask 077
cd "${1:?pass an existing output directory}"
mkdir media
for i in {0..11}; do
 case "$i" in
  0) seconds=1;; 1) seconds=10;; 2) seconds=30;; 3) seconds=60;; 4) seconds=61;; *) seconds=3;;
 esac
 ffmpeg -loglevel error -nostdin -f lavfi -i "testsrc2=s=320x240:r=12:d=$seconds" -vf "hue=h=$((i*17))" -an -c:v libx264 -preset veryfast -threads 2 -movflags faststart "media/$i.mp4"
done
ffmpeg -loglevel error -nostdin -i media/5.mp4 -threads 2 media/12.gif
du -sh media
