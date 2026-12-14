#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SVG="$ROOT/Resources/AppIcon.svg"
ICONSET="$ROOT/Resources/Xshot.iconset"
ICNS="$ROOT/Resources/Xshot.icns"
CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
WORK="$(mktemp -d)"
MASTER="$WORK/icon-1024.png"

python3 - "$SVG" <<'PY'
import math
import sys

target = sys.argv[1]
center = 512
radius = 412
exponent = 5
points = []
for step in range(360):
    angle = math.radians(step)
    cos = math.cos(angle)
    sin = math.sin(angle)
    x = center + radius * math.copysign(abs(cos) ** (2 / exponent), cos)
    y = center + radius * math.copysign(abs(sin) ** (2 / exponent), sin)
    points.append("%.2f %.2f" % (x, y))
body = "M" + " L".join(points) + " Z"

svg = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#3A6BFF"/>
      <stop offset="1" stop-color="#1F49D9"/>
    </linearGradient>
  </defs>
  <path d="%s" fill="url(#bg)"/>
  <g fill="none" stroke="#FFFFFF" stroke-width="60" stroke-linecap="round" stroke-linejoin="round">
    <path d="M296 406 V296 H406"/>
    <path d="M618 296 H728 V406"/>
    <path d="M728 618 V728 H618"/>
    <path d="M406 728 H296 V618"/>
  </g>
  <circle cx="512" cy="512" r="58" fill="#FF4D4F"/>
</svg>
""" % body

with open(target, "w") as handle:
    handle.write(svg)
PY

"$CHROME" --headless=new --disable-gpu --hide-scrollbars --default-background-color=00000000 \
    --virtual-time-budget=1500 --window-size=1024,1024 --screenshot="$MASTER" "file://$SVG" >/dev/null 2>&1

rm -rf "$ICONSET"
mkdir -p "$ICONSET"
for spec in "16x16:16" "16x16@2x:32" "32x32:32" "32x32@2x:64" "128x128:128" "128x128@2x:256" "256x256:256" "256x256@2x:512" "512x512:512" "512x512@2x:1024"; do
    name="${spec%%:*}"
    size="${spec##*:}"
    sips -z "$size" "$size" "$MASTER" --out "$ICONSET/icon_$name.png" >/dev/null
done

iconutil -c icns "$ICONSET" -o "$ICNS"
rm -rf "$ICONSET" "$WORK"
echo "Built: $ICNS"
