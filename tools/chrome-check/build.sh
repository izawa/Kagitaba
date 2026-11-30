#!/bin/bash
# Chrome での確認（docs/chrome-check.md）に使う、使い捨ての部品を build/chrome-check/ に作る。
#   tools/chrome-check/build.sh                    部品を作る（SIGN_IDENTITY に Developer ID の証明書の名前が要る）
#   tools/chrome-check/build.sh register 置き場所 種類   ホストを登録する。置き場所は profile（確認用のプロファイル）か default（通常の Chrome）、
#                                                  種類は plain（起動制約なし）か constrained（親を Google Chrome に限る）
#   tools/chrome-check/build.sh unregister         両方の置き場所から登録を消す
# 識別子は製品と重ならない org.izawa.spike.chromecheck.* を使う。
set -euo pipefail
cd "$(dirname "$0")/../.."
out="$PWD/build/chrome-check"
name=org.izawa.spike.chromecheck
profile_hosts="$out/profile/NativeMessagingHosts"
default_hosts="$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts"

# 登録ファイルを消すのは、この部品が書いたもの（path が build/chrome-check/ のホストを指すもの）に限る。
# 両方の置き場所を先に調べ、どちらかに別の登録ファイルがあれば、何も消さずに止める。
remove_ours() {
    local file found=()
    for file in "$profile_hosts/$name.json" "$default_hosts/$name.json"; do
        [[ -e $file ]] || continue
        if grep -qxF "  \"path\": \"$out/host-plain\"," "$file" || grep -qxF "  \"path\": \"$out/host-constrained\"," "$file"; then
            found+=("$file")
        else
            echo "この部品が書いたものでない登録ファイルがあるので止めます：$file" >&2
            exit 1
        fi
    done
    rm -f "${found[@]+"${found[@]}"}"
}
case $out in *[\"\\]*) echo "作業場所のパスに \" か \\ があると登録ファイルを書けません" >&2; exit 1 ;; esac

case ${1:-build} in
register)
    case ${2:-} in profile) dir=$profile_hosts ;; default) dir=$default_hosts ;; *) echo "置き場所は profile か default" >&2; exit 2 ;; esac
    case ${3:-} in plain|constrained) ;; *) echo "種類は plain か constrained" >&2; exit 2 ;; esac
    remove_ours
    mkdir -p "$dir"
    cat > "$dir/$name.json" <<EOF
{
  "name": "$name",
  "description": "Kagitaba の確認用（使い捨て）",
  "path": "$out/host-$3",
  "type": "stdio",
  "allowed_origins": ["chrome-extension://$(cat "$out/extension-id")/"]
}
EOF
    echo "登録しました：$dir/$name.json（host-$3）"
    exit 0 ;;
unregister)
    remove_ours
    echo "登録を消しました"
    exit 0 ;;
build) ;;
*) echo "使い方は先頭の説明を見てください" >&2; exit 2 ;;
esac

: "${SIGN_IDENTITY:?Developer ID の証明書の名前を SIGN_IDENTITY に入れてください}"
mkdir -p "$out/tmp" "$out/cache"
export TMPDIR="$out/tmp" CLANG_MODULE_CACHE_PATH="$out/cache"
target="$(uname -m)-apple-macosx14.0"
flags=(-swift-version 5 -target "$target" -O -module-cache-path "$out/cache")

# ホスト。起動制約なしと、親を Google Chrome（チーム EQHXZ8M8AV、識別子 com.google.Chrome）に限るものの2つを作る。
swiftc "${flags[@]}" -framework Security tools/chrome-check/host.swift -o "$out/host-plain"
cp "$out/host-plain" "$out/host-constrained"
cat > "$out/parent.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>team-identifier</key><string>EQHXZ8M8AV</string>
<key>signing-identifier</key><string>com.google.Chrome</string>
</dict></plist>
EOF
# 時刻印は手元の確認には要らないので付けない（Apple の時刻印サーバーに送らない）。
codesign --force --options runtime --timestamp=none --identifier "$name.host" --sign "$SIGN_IDENTITY" "$out/host-plain"
codesign --force --options runtime --timestamp=none --identifier "$name.host" --sign "$SIGN_IDENTITY" \
    --launch-constraint-parent "$out/parent.plist" "$out/host-constrained"

# 承認役のアプリ。
app="$out/ChromeCheckPrompt.app/Contents"
rm -rf "$out/ChromeCheckPrompt.app"
mkdir -p "$app/MacOS"
swiftc "${flags[@]}" -parse-as-library -framework AppKit tools/chrome-check/prompt.swift -o "$app/MacOS/ChromeCheckPrompt"
cat > "$app/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$name.prompt</string>
<key>CFBundleName</key><string>ChromeCheckPrompt</string>
<key>CFBundleExecutable</key><string>ChromeCheckPrompt</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
EOF
codesign --force --sign - "$out/ChromeCheckPrompt.app"

# 拡張機能。鍵は初回だけ作り、ID を固定する。鍵は build/ の中に置き、リポジトリには入れない。
[[ -f "$out/key.pem" ]] || openssl genrsa -out "$out/key.pem" 2048 2>/dev/null
public=$(openssl rsa -in "$out/key.pem" -pubout -outform DER 2>/dev/null | base64 | tr -d '\n')
# 拡張機能の ID は、公開鍵の SHA-256 の先頭16バイトを16進にし、0〜f を a〜p に置き換えたもの。
openssl rsa -in "$out/key.pem" -pubout -outform DER 2>/dev/null | shasum -a 256 | cut -c1-32 | tr '0-9a-f' 'a-p' > "$out/extension-id"
rm -rf "$out/extension"
cp -R tools/chrome-check/extension "$out/extension"
cat > "$out/extension/manifest.json" <<EOF
{
  "manifest_version": 3,
  "name": "Kagitaba の確認用",
  "version": "0.0.1",
  "minimum_chrome_version": "106",
  "key": "$public",
  "permissions": ["nativeMessaging"],
  "action": {"default_title": "Kagitaba の確認"},
  "background": {"service_worker": "worker.js"}
}
EOF
mkdir -p "$out/profile"
echo "作りました：$out（拡張機能の ID：$(cat "$out/extension-id")）"
