#!/bin/bash
# Local macOS smoke tests. Requires Swift and ffmpeg with libx264.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
ffmpeg -v error -f lavfi -i "color=c=red:s=640x360:r=30:d=3" \
    -f lavfi -i "color=c=lime:s=640x360:r=30:d=3" -f lavfi -i "color=c=blue:s=640x360:r=30:d=3" \
    -filter_complex "[0:v][1:v][2:v]concat=n=3:v=1:a=0" -c:v libx264 -pix_fmt yuv420p "$tmp/Scene-colors.mp4"
ffmpeg -v error -f lavfi -i 'testsrc2=s=640x360:r=24:d=4' -c:v libx264 -pix_fmt yuv420p "$tmp/Reference.mp4"
ffmpeg -v error -i "$tmp/Scene-colors.mp4" -vf fps=1 "$tmp/Frame-%02d.png"
flags=()
if [ "${FRAMEWISE_VMAF:-0}" = "1" ]; then
    out=".cache/libvmaf-${LIBVMAF_VERSION:-3.1.0}/out"
    flags=(-D FRAMEWISE_VMAF -import-objc-header vmaf-bridge.h -I "$out/include"
           -Xlinker "$out/lib/libvmaf.a" -Xlinker -lc++)
fi
swiftc ${flags[@]+"${flags[@]}"} -target "$(uname -m)-apple-macosx14.0" \
    Theme.swift MediaEngine.swift ColorTimeline.swift TemporalAnalyzer.swift \
    Scopes.swift ErrorAnalyzer.swift VMAFEngine.swift Tests/TimelineTests.swift -o "$tmp/tests"
"$tmp/tests" "$tmp"
