#!/bin/bash
# アイコンと dmg の背景を、Bundle/Art の SVG から作る。SVG を直したときだけ実行し、できた画像もコミットする
# （build.sh と tools/make-dmg.sh は、できた画像を使うだけ）。librsvg の rsvg-convert を使う。
#   Bundle/AppIcon.icns          アプリのアイコン（Dock、Finder）。app-icon.svg から
#   Bundle/DocumentIcon.icns     Finder で .age ファイルに付ける書類のアイコン。document-icon.svg から
#   Bundle/DMG/VolumeIcon.icns   dmg をマウントしたときのディスクのアイコン。volume-icon.svg から
#   Bundle/DMG/background.tiff   dmg を開いたウインドウの背景。1 倍と 2 倍を 1 つにまとめる。dmg-background.svg から
set -euo pipefail
cd "$(dirname "$0")/.."
command -v rsvg-convert >/dev/null || { echo "rsvg-convert がありません（brew install librsvg）" >&2; exit 1; }
art="$PWD/Bundle/Art"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# 書類とディスクのアイコンは AppIcon.png を参照するので、SVG と同じ場所で描く
cp "$art"/*.svg "$work/"
rsvg-convert -w 1024 -h 1024 -o "$work/AppIcon.png" "$work/app-icon.svg"

icns() {   # icns <1024px の PNG> <出力.icns>
    local set="$work/$(basename "$2" .icns).iconset"
    mkdir "$set"
    for size in 16 32 128 256 512; do
        sips -z $size $size "$1" --out "$set/icon_${size}x${size}.png" >/dev/null
        sips -z $((size * 2)) $((size * 2)) "$1" --out "$set/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "$set" -o "$2"
    echo "$2"
}

icns "$work/AppIcon.png" Bundle/AppIcon.icns
(cd "$work" && rsvg-convert -w 1024 -h 1024 -o document.png document-icon.svg && rsvg-convert -w 1024 -h 1024 -o volume.png volume-icon.svg)
icns "$work/document.png" Bundle/DocumentIcon.icns
mkdir -p Bundle/DMG
icns "$work/volume.png" Bundle/DMG/VolumeIcon.icns

rsvg-convert -w 1080 -h 760 -o "$work/background@2x.png" "$work/dmg-background.svg"
rsvg-convert -w 540 -h 380 -o "$work/background.png" "$work/dmg-background.svg"
# 2 倍の画像を 144dpi にしておくと、Finder が Retina の画面で 2 倍の方を使う
sips -s dpiWidth 144 -s dpiHeight 144 "$work/background@2x.png" >/dev/null
tiffutil -cathidpicheck "$work/background.png" "$work/background@2x.png" -out Bundle/DMG/background.tiff 2>/dev/null
echo Bundle/DMG/background.tiff
