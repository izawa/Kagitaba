#!/bin/bash
# 見た目を整えた dmg を作る（署名はしない。tools/release.sh が続けて行う）。
#   tools/make-dmg.sh <アプリ.app> <出力.dmg> <ボリューム名>
#
# Bundle/DMG の画像を使う（作り方は tools/make-art.sh）。
#   - 開いたウインドウ：540×380、背景に矢印、左にアプリ・右に Applications、ツールバーなし
#   - マウントしたときのアイコン：VolumeIcon.icns
# ウインドウの設定は Finder に AppleScript でさせ、dmg の中の .DS_Store に残す。
# そのため画面のある Mac で実行する。初回は「Finder を操作しようとしています」の許可を求められる。
set -euo pipefail

[[ $# == 3 ]] || { echo "使い方: $0 <アプリ.app> <出力.dmg> <ボリューム名>" >&2; exit 2; }
app="$1"; out="$2"; volname="$3"
root="$(cd "$(dirname "$0")/.." && pwd)"
art="$root/Bundle/DMG"
app_name="$(basename "$app")"
mount="/Volumes/$volname"

if [[ -e "$mount" ]]; then
    echo "$mount が使われています。取り出してから実行してください。" >&2
    exit 1
fi

work="$(mktemp -d)"
device=""
# 取り出すのは、自分がマウントしたデバイスだけにする。同じ名前の別のボリュームには触れない
cleanup() {
    [[ -n "$device" ]] && { hdiutil detach "$device" -quiet || hdiutil detach "$device" -quiet -force || echo "$device を取り出せませんでした" >&2; }
    rm -rf "$work"
}
trap cleanup EXIT

staging="$work/staging"
mkdir -p "$staging/.background"
ditto "$app" "$staging/$app_name"
ln -s /Applications "$staging/Applications"
cp "$art/background.tiff" "$staging/.background/background.tiff"

# 書き込める形で作ってマウントし、Finder に見た目を設定させる。.DS_Store を書く余白を足しておく
size_mb=$(( $(du -sm "$staging" | cut -f1) + 20 ))
hdiutil create -volname "$volname" -srcfolder "$staging" -fs HFS+ -format UDRW -size "${size_mb}m" -ov "$work/rw.dmg" >/dev/null
# 出力の1行目の先頭がイメージ全体のデバイス。各行はタブ区切りで、マウント先には空白が入りうる
attached=$(hdiutil attach "$work/rw.dmg" -readwrite -noverify -noautoopen)
device=$(awk 'NR == 1 { print $1 }' <<<"$attached")
awk -F'\t' -v m="$mount" '$NF == m { found = 1 } END { exit !found }' <<<"$attached" \
    || { echo "$mount にマウントできませんでした" >&2; exit 1; }

osascript <<APPLESCRIPT
tell application "Finder"
    tell disk "$volname"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        -- 窓の枠の座標。中身が 540×380 になるよう、高さにタイトルバーの分を足す
        set the bounds of container window to {200, 120, 740, 528}
        set opts to the icon view options of container window
        set arrangement of opts to not arranged
        set icon size of opts to 128
        set text size of opts to 13
        set background picture of opts to file ".background:background.tiff"
        set position of item "$app_name" of container window to {140, 180}
        set position of item "Applications" of container window to {400, 180}
        close
        open
        update without registering applications
        delay 2
        close
    end tell
end tell
APPLESCRIPT

# Finder が .DS_Store を書き終えるのを待つ
for _ in $(seq 1 20); do [[ -f "$mount/.DS_Store" ]] && break; sleep 0.5; done
[[ -f "$mount/.DS_Store" ]] || { echo "Finder が .DS_Store を書きませんでした" >&2; exit 1; }
# ディスクのアイコンは、Finder の設定の後に付ける。先に付けると Finder が消す
cp "$art/VolumeIcon.icns" "$mount/.VolumeIcon.icns"
SetFile -c icnC "$mount/.VolumeIcon.icns"
SetFile -a C "$mount"   # ボリュームに .VolumeIcon.icns を使わせる
[[ "$(GetFileInfo -a "$mount")" == *C* ]] || { echo "ボリュームにカスタムアイコンの印が付いていません" >&2; exit 1; }
sync
hdiutil detach "$device" -quiet
device=""

rm -f "$out"
hdiutil convert "$work/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$out" >/dev/null
echo "$out"
