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
# Four video-range PQ patches near 100, 203, 1000 and 10000 nits.
if ffmpeg -hide_banner -encoders 2>/dev/null | grep ' libx265 ' >/dev/null; then
    ffmpeg -v error -f lavfi -i "nullsrc=s=640x360:r=24:d=3,format=yuv420p10le,geq=lum='if(lt(X,160),509,if(lt(X,320),573,if(lt(X,480),723,940)))':cb=512:cr=512" \
        -pix_fmt yuv420p10le -c:v libx265 -preset ultrafast -tag:v hvc1 \
        -color_primaries bt2020 -colorspace bt2020nc -color_trc smpte2084 \
        -x265-params 'lossless=1:log-level=error:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:max-cll=10000,3000:master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(100000000,1)' "$tmp/PQSteps.mp4"
fi
flags=()
if [ "${FRAMEWISE_VMAF:-0}" = "1" ]; then
    out=".cache/libvmaf-${LIBVMAF_VERSION:-3.1.0}/out"
    flags=(-D FRAMEWISE_VMAF -import-objc-header vmaf-bridge.h -I "$out/include"
           -Xlinker "$out/lib/libvmaf.a" -Xlinker -lc++)
fi
swiftc ${flags[@]+"${flags[@]}"} -target "$(uname -m)-apple-macosx14.0" \
    Theme.swift MediaEngine.swift ColorTimeline.swift TemporalAnalyzer.swift \
    Scopes.swift HDRAnalysis.swift SpectrumLocus.swift ShaderSource.swift JogControl.swift ErrorAnalyzer.swift VMAFEngine.swift Tests/TimelineTests.swift Tests/InstrumentTests.swift -o "$tmp/tests"
"$tmp/tests" "$tmp"
