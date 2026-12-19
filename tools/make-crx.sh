#!/bin/bash
# 拡張機能のフォルダから、署名した .crx（CRX3）を作る。Chrome ウェブストアの「検証済み CRX アップロード」に上げる。
#   tools/make-crx.sh <拡張機能のフォルダ> <出力の .crx>
# 署名は Chrome に任せ（ストアの資料が示す --pack-extension）、できた .crx を openssl で確かめてから出力に置く。
# 秘密鍵は RSA 2048 のものを置いた場所から読む。コピーも表示もしない。
# 別の鍵や Chrome を使うときは、環境変数 CRX_SIGNING_KEY・CHROME で渡す。
set -euo pipefail

signing_key="${CRX_SIGNING_KEY:-$HOME/.config/kagitaba/crx-signing-key.pem}"
chrome="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"

if [[ $# != 2 || ! -d "$1" ]]; then
    echo "使い方: $0 <拡張機能のフォルダ> <出力の .crx>" >&2
    exit 2
fi
source_dir="$1"
output="$2"
[[ -f "$signing_key" ]] || { echo "CRX の署名用の秘密鍵（$signing_key）がありません。" >&2; exit 1; }
[[ ! "$output" -ef "$signing_key" ]] || { echo "出力に、署名用の秘密鍵を指定しています。" >&2; exit 1; }
[[ -x "$chrome" ]] || { echo "Chrome（$chrome）がありません。" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Chrome は、フォルダの隣に <フォルダ名>.crx を書く。使っている Chrome に処理が渡らないよう、プロファイルも別にする
cp -R "$source_dir" "$work/extension"
"$chrome" --user-data-dir="$work/profile" --no-first-run --no-message-box \
    --pack-extension="$work/extension" --pack-extension-key="$signing_key"
crx="$work/extension.crx"
[[ -f "$crx" ]] || { echo "Chrome が .crx を作りませんでした。" >&2; exit 1; }

# byte_range <ファイル> <先頭からの位置> <長さ>
byte_range() { dd if="$1" bs=1 skip="$2" count="$3" 2>/dev/null; }
fail() { echo ".crx の確かめに失敗しました: $1" >&2; exit 1; }

# CRX3 の並びは、"Cr24"、バージョン 3、ヘッダーの長さ（どちらも 4 バイトのリトルエンディアン）、ヘッダー、zip。
# RSA 2048 の鍵 1 本で署名したヘッダーは 581 バイトで、公開鍵（294）、署名（256）、ID（16）の位置が決まる
[[ "$(byte_range "$crx" 0 12 | xxd -p)" == "437232340300000045020000" ]] || fail "CRX3 の先頭の 12 バイトが違う"
openssl pkey -in "$signing_key" -pubout -outform DER -out "$work/public.der"
openssl pkey -in "$signing_key" -pubout -out "$work/public.pem"
[[ "$(wc -c < "$work/public.der" | tr -d ' ')" == 294 ]] || fail "鍵が RSA 2048 でない"
crx_id="$(shasum -a 256 "$work/public.der" | cut -c1-32)"

{ printf '\x12\xac\x04\x0a\xa6\x02'; cat "$work/public.der"; printf '\x12\x80\x02'; } > "$work/expected-head"
{ printf '\x82\xf1\x04\x12\x0a\x10'; xxd -r -p <<<"$crx_id"; } > "$work/expected-tail"
byte_range "$crx" 12 303 | cmp -s - "$work/expected-head" || fail "ヘッダーの公開鍵が、署名用の鍵のものと違う"
byte_range "$crx" 571 22 | cmp -s - "$work/expected-tail" || fail "ヘッダーの ID が、署名用の鍵のものと違う"

# 署名の対象は、"CRX3 SignedData\0"、署名するデータの長さ（18）、署名するデータ（ID の 18 バイト）、zip
byte_range "$crx" 315 256 > "$work/signature"
tail -c +594 "$crx" > "$work/payload.zip"
{ printf 'CRX3 SignedData\0\x12\0\0\0'; tail -c 18 "$work/expected-tail"; cat "$work/payload.zip"; } > "$work/signed"
openssl dgst -sha256 -verify "$work/public.pem" -signature "$work/signature" "$work/signed" >/dev/null 2>&1 \
    || fail "署名が、署名用の鍵で検証できない"

# 中身が、渡したフォルダと同じことを確かめる
mkdir "$work/unpacked"
unzip -q "$work/payload.zip" -d "$work/unpacked"
diff -r "$source_dir" "$work/unpacked" >&2 || fail "中身が、渡したフォルダと違う"

cp "$crx" "$output"
