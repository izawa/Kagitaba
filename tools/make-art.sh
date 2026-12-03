#!/bin/bash
# アイコンと dmg の背景を、Bundle/Art の SVG から作る。SVG を直したときだけ実行し、できた画像もコミットする
# （build.sh と tools/make-dmg.sh は、できた画像を使うだけ）。librsvg の rsvg-convert を使う。
#   Bundle/AppIcon.icns          アプリのアイコン（Dock、Finder）。app-icon.svg から
#   Bundle/DocumentIcon.icns     Finder で .age ファイルに付ける書類のアイコン。document-icon.svg から
#   Bundle/DMG/VolumeIcon.icns   dmg をマウントしたときのディスクのアイコン。volume-icon.svg から
#   Bundle/DMG/background.tiff   dmg を開いたウインドウの背景。1 倍と 2 倍を 1 つにまとめる。dmg-background.svg から
#   BrowserExtension/icons/      Chrome 拡張機能のアイコン。app-icon.svg から。16・32・48 は角丸四角を枠いっぱいに描き、
#                                128 はストアの指定どおり 96 の絵の周りに 16 ずつ透明の余白を置く（ストアの掲載のアイコンにも使う）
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

# Chrome 拡張機能のアイコン。小さい寸法では余白を削り、角丸四角（1024 グリッドの 100〜924）を枠に合わせる
mkdir -p BrowserExtension/icons
sed 's/viewBox="0 0 1024 1024"/viewBox="100 100 824 824"/' "$work/app-icon.svg" > "$work/app-icon-tight.svg"
for size in 16 32 48; do
    rsvg-convert -w $size -h $size -o "BrowserExtension/icons/$size.png" "$work/app-icon-tight.svg"
    echo "BrowserExtension/icons/$size.png"
done
# 128 は、角丸四角が 96 になる大きさ（1024 × 96 / 824 ≒ 119）で描き、透明のまま 128 に広げる
rsvg-convert -w 119 -h 119 -o "$work/icon-119.png" "$work/app-icon.svg"
sips -p 128 128 "$work/icon-119.png" --out BrowserExtension/icons/128.png >/dev/null
echo BrowserExtension/icons/128.png
