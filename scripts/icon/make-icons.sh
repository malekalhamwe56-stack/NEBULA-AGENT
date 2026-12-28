#!/bin/sh
# Rebuilds the three app icons. Needs a C compiler and Python with Pillow.
set -e
cd "$(dirname "$0")"
work=$(mktemp -d)
cc -O2 -o "$work/orb" orb.c -lm
for style in light dark tinted; do
    "$work/orb" "$style" 1024 > "$work/$style.ppm"
    python3 -c "import sys; from PIL import Image; Image.open(sys.argv[1]).save(sys.argv[2])" \
        "$work/$style.ppm" "../../App/Assets.xcassets/AppIcon.appiconset/icon-$style.png"
done
rm -r "$work"
