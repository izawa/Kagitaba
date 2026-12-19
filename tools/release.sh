#!/bin/bash
# 配布用の dmg を作る。Developer ID での署名・公証・staple・確かめまでを行う。GitHub Releases への公開はしない。
#   tools/release.sh                → build/Kagitaba-<版>-<CPU>.dmg を作り、Apple の公証を通す。
#                                     Chrome ウェブストアに上げる build/Kagitaba-extension-<版>.zip と、
#                                     同じ中身に署名した build/Kagitaba-extension-<版>.crx も作る
#   tools/release.sh --no-notarize  → 署名した build/Kagitaba-<版>-<CPU>-unnotarized.dmg を作るところまで
#                                     （dmg を公証に提出しない。署名の時刻印のために時刻印サーバーには接続する）
# CPU はビルドした Mac のもの（arm64 など）で、その CPU の Mac でだけ動く。
#
# 前もって要るもの：
#   - Developer ID Application の証明書と秘密鍵（ログインキーチェーンに置く）
#   - notarytool の認証情報（xcrun notarytool store-credentials で、ログインキーチェーンに保存したもの）
#   - .crx の署名用の秘密鍵（~/.config/kagitaba/crx-signing-key.pem）と Chrome
# 別のものを使うときは、環境変数 SIGN_IDENTITY・NOTARY_PROFILE・CRX_SIGNING_KEY・CHROME で渡す。
set -euo pipefail

sign_identity="${SIGN_IDENTITY:-Developer ID Application: Yukimitsu Izawa (FJYY683YHH)}"
notary_profile="${NOTARY_PROFILE:-developer-id-notary}"

notarize=1
case "${1:-}" in
    "") ;;
    --no-notarize) notarize=0 ;;
    *) echo "使い方: $0 [--no-notarize]" >&2; exit 2 ;;
esac

cd "$(dirname "$0")/.."
root="$PWD"

# ビルド番号はコミット数なので、このリポジトリの完全な履歴が要る
if [[ "$(git rev-parse --show-toplevel)" != "$(pwd -P)" || "$(git rev-parse --is-shallow-repository)" != false ]]; then
    echo "このリポジトリの完全な履歴（浅いクローンでないもの）で実行してください。" >&2
    exit 1
fi
# 配布物とコミットを対応させるため、手元の変更（未追跡のファイルを含む）が混じった状態では作らない
status=$(git status --porcelain --untracked-files=normal)   # 取得に失敗したら set -e で止まる
if [[ -n "$status" ]]; then
    echo "コミットしていない変更があります。コミットしてから実行してください。" >&2
    exit 1
fi

SIGN_IDENTITY="$sign_identity" ./build.sh

app="$root/build/Kagitaba.app"
# 作業場所の絶対パス（ユーザー名を含む）が実行ファイルに残っていれば配らない
for exe in "$app/Contents/MacOS/Kagitaba" "$app/Contents/Helpers/agiledump" "$app/Contents/Helpers/kagitaba-chrome-host"; do
    if LC_ALL=C grep -a -q "$HOME" "$exe"; then
        echo "$exe に作業場所のパスが残っています。" >&2
        exit 1
    fi
done
version="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist")"
name="Kagitaba-$version-$(uname -m)"
[[ $notarize == 1 ]] || name="$name-unnotarized"

final="$root/build/$name.dmg"
# 確かめ終えるまでは一時的な名前で作る。失敗しても、前に作った同じ名前の dmg を消さない
dmg="$root/build/.$name.partial.dmg"
trap 'rm -f "$dmg"' EXIT

# Chrome ウェブストアに上げる拡張機能の zip。アプリに同梱したものから作り、manifest の key だけを除く
# （ID はストアが決め、key はストアの公開鍵なので、手元から読み込むときだけ要る）
extension="$app/Contents/Resources/BrowserExtension"
extension_zip="$root/build/Kagitaba-extension-$version.zip"
echo "▶ $extension_zip を作成"
key="$(plutil -extract key raw "$extension/manifest.json")"
key_id="$(base64 -d <<<"$key" | shasum -a 256 | cut -c1-32 | tr 0-9a-f a-p)"
app_id="$(sed -n 's/^ *static let id = "\([a-p]*\)"$/\1/p' Sources/BrowserIdentity.swift)"
if [[ "$key_id" != "$app_id" ]]; then
    echo "manifest の key の ID（$key_id）が、本体の許す ID（$app_id）と違います。" >&2
    exit 1
fi
if [[ "$(plutil -extract version raw "$extension/manifest.json")" != "$version" ]]; then
    echo "拡張機能の版が、アプリの版（$version）と違います。" >&2
    exit 1
fi
# Chrome は、動いている OS のキーも default もないショートカットの指定を不正として扱う（ストアの Linux での試験に落ちる）
if ! plutil -extract commands._execute_action.suggested_key.default raw "$extension/manifest.json" >/dev/null 2>&1; then
    echo "拡張機能のショートカットに default がありません。" >&2
    exit 1
fi
stage="$(mktemp -d)"
trap 'rm -f "$dmg"; rm -rf "$stage"' EXIT
# 決めたファイルだけを入れる（git が無視する手元のファイルが、同梱のフォルダに紛れていても上げない）
files=(manifest.json worker.js form.js icons/16.png icons/32.png icons/48.png icons/128.png)
staged="$stage/extension"
mkdir -p "$staged/icons"
for file in "${files[@]}"; do
    [[ -f "$extension/$file" ]] || { echo "拡張機能に $file がありません。" >&2; exit 1; }
    cp "$extension/$file" "$staged/$file"
done
plutil -remove key "$staged/manifest.json"
# 確かめ終えるまでは一時的な名前で作る。失敗しても、前に作った同じ名前の zip を消さない
partial_zip="$root/build/.Kagitaba-extension-$version.partial.zip"
trap 'rm -f "$dmg" "$partial_zip"; rm -rf "$stage"' EXIT
rm -f "$partial_zip"
(cd "$staged" && zip -X -q "$partial_zip" "${files[@]}")
# zip の中の manifest を取り出し、読めること、版が合うこと、key がないことを確かめてから置き換える
unzip -p "$partial_zip" manifest.json > "$stage/packaged-manifest.json"
if [[ "$(plutil -extract version raw "$stage/packaged-manifest.json")" != "$version" ]]; then
    echo "zip の manifest の版が、アプリの版（$version）と違います。" >&2
    exit 1
fi
plutil -extract key raw "$stage/packaged-manifest.json" >/dev/null 2>&1 && { echo "zip の manifest に key が残っています。" >&2; exit 1; }

# zip と同じ中身に署名した .crx。ストアで「検証済み CRX アップロード」を有効にしたあとは、zip の代わりにこれを上げる
extension_crx="$root/build/Kagitaba-extension-$version.crx"
echo "▶ $extension_crx を作成"
partial_crx="$root/build/.Kagitaba-extension-$version.partial.crx"
trap 'rm -f "$dmg" "$partial_zip" "$partial_crx"; rm -rf "$stage"' EXIT
tools/make-crx.sh "$staged" "$partial_crx"
# zip と .crx の両方を確かめ終えてから置き換える（片方だけが新しい状態を残さない）
mv -f "$partial_zip" "$extension_zip"
mv -f "$partial_crx" "$extension_crx"
unzip -l "$extension_zip"

echo "▶ $final を作成"
tools/make-dmg.sh "$app" "$dmg" "Kagitaba $version"
codesign --force --timestamp --sign "$sign_identity" "$dmg"
codesign --verify --verbose=2 "$dmg"

if [[ $notarize == 0 ]]; then
    mv -f "$dmg" "$final"
    shasum -a 256 "$final"
    echo "署名した dmg を作りました（公証はしていません）: $final"
    exit 0
fi

echo "▶ 公証を申請（数分かかる）"
# 通らなかったときも理由のログを出せるよう、notarytool の失敗でここでは止めない
result="$(xcrun notarytool submit "$dmg" --keychain-profile "$notary_profile" --wait 2>&1)" || true
echo "$result"
if ! grep -q "status: Accepted" <<<"$result"; then
    id="$(awk '/^ *id:/ { print $2; exit }' <<<"$result")"
    echo "公証が通りませんでした。理由は次のログを見てください。" >&2
    [[ -n "$id" ]] && xcrun notarytool log "$id" --keychain-profile "$notary_profile" >&2
    exit 1
fi

echo "▶ 公証の結果を dmg に付ける"
xcrun stapler staple "$dmg"

echo "▶ 確かめ"
xcrun stapler validate "$dmg"
spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
mv -f "$dmg" "$final"
shasum -a 256 "$final"
echo "配布できる dmg ができました: $final"
