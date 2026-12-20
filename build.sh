#!/bin/bash
# アプリと取り込みコマンドをビルドする。
#   ./build.sh          ローカル起動用に署名する（アドホック署名）
#   ./build.sh test     さらに Go と Swift の試験を実行する
#   ./build.sh fixture  手作業での動作確認に使う架空の保管庫を build/manual/ に作る
# 環境変数 SIGN_IDENTITY に Developer ID の証明書の名前を渡すと、配布用に署名する（tools/release.sh が使う）。
set -euo pipefail
cd "$(dirname "$0")"
build="$PWD/build"
export TMPDIR="$build/tmp"
export GOCACHE="$build/cache/go"
export GOMODCACHE="$build/cache/modules"
export GOTELEMETRY=off
export MACOSX_DEPLOYMENT_TARGET=14.0
export CLANG_MODULE_CACHE_PATH="$build/cache/clang"
mkdir -p "$TMPDIR" "$GOCACHE" "$GOMODCACHE" "$CLANG_MODULE_CACHE_PATH" "$build/lib" "$build/cache/swift"
arch=$(uname -m)
app="$build/Kagitaba.app/Contents"
rm -rf "$build/Kagitaba.app"
mkdir -p "$app/MacOS" "$app/Resources" "$app/Helpers"
go build -trimpath -buildmode=c-archive -o "$build/lib/kagitaba.a" ./Bridge
# 1Password からの移行に使う取り込みコマンド
go build -trimpath -o "$build/agiledump" ./cmd/agiledump
# -Xlinker -S は、リンカーがデバッグ用の対応表（作業場所の絶対パスを含む）を実行ファイルに書かないようにする。
swiftflags=(-swift-version 5 -target "$arch-apple-macosx14.0" -O -parse-as-library -module-cache-path "$build/cache/swift" -Xlinker -S
    -import-objc-header "$build/lib/kagitaba.h" "$build/lib/kagitaba.a"
    -framework Security -framework CoreFoundation -framework AppKit -framework SwiftUI -framework LocalAuthentication)
swiftc "${swiftflags[@]}" Sources/*.swift -o "$app/MacOS/Kagitaba"
# Chrome 拡張機能のネイティブホスト。Go のブリッジはリンクせず、本体と共有するのは長さ付き JSON と署名の確認だけ。
swiftc -swift-version 5 -target "$arch-apple-macosx14.0" -O -module-cache-path "$build/cache/swift" -Xlinker -S -framework Security \
    ChromeHost/main.swift Sources/Frames.swift Sources/BrowserIdentity.swift -o "$app/Helpers/kagitaba-chrome-host"
cp Bundle/Info.plist "$app/Info.plist"
# 「Kagitaba について」で個々のビルドを見分けられるよう、ビルド番号にコミット数を、KagitabaCommit にコミットを入れる。
# コミットしていない変更（未追跡のファイルを含む）があるときは、コミットの後ろに「+」を付ける。
# このディレクトリが Git の作業ツリーの最上位でないとき（展開したソースなど）は、ほかのリポジトリの履歴を拾わないよう 0 と unknown にする
build_number=0 commit=unknown
if [[ "$(git rev-parse --show-toplevel 2>/dev/null)" == "$(pwd -P)" ]]; then
    build_number=$(git rev-list --count HEAD)
    commit=$(git rev-parse --short HEAD)
    [[ -z "$(git status --porcelain --untracked-files=normal)" ]] || commit="$commit+"
fi
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build_number" -c "Add :KagitabaCommit string $commit" "$app/Info.plist"
cp -R Bundle/ja.lproj "$app/Resources/"
cp LICENSE Bundle/third-party-licenses.txt Bundle/AppIcon.icns Bundle/DocumentIcon.icns "$app/Resources/"
# 利用者が「パッケージ化されていない拡張機能を読み込む」で選ぶ拡張機能。本体と版がずれないよう同梱する。
cp -R BrowserExtension "$app/Resources/BrowserExtension"
# 取り込みコマンドもアプリに同梱し、配布用の dmg から使えるようにする
cp "$build/agiledump" "$app/Helpers/agiledump"
if [[ -n ${SIGN_IDENTITY:-} ]]; then
    # 公証に必要な Hardened Runtime と時刻印を付ける。中の実行形式から順に署名する
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$app/Helpers/agiledump"
    # 正規の識別子のホストには必ず起動制約を付ける。制約がないと、直接起動して要求を流せる。
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" --identifier org.izawa.Kagitaba.BrowserHost \
        --launch-constraint-parent Bundle/ChromeHostParent.plist "$app/Helpers/kagitaba-chrome-host"
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$build/Kagitaba.app"
    codesign --verify --strict --deep --verbose=2 "$build/Kagitaba.app"
else
    codesign --force --sign - "$app/Helpers/agiledump"
    # アドホック署名では、本体とホストが互いの署名を認めないので、連携は動かない。
    codesign --force --sign - --identifier org.izawa.Kagitaba.BrowserHost "$app/Helpers/kagitaba-chrome-host"
    codesign --force --sign - "$build/Kagitaba.app"
fi
if [[ ${1:-} == test ]]; then
    # Go の試験が合成データから書き出した保管庫を、Swift の試験で開く。
    interop=$(mktemp -d "$TMPDIR/interop.XXXXXX")
    trap 'rm -rf "$interop"' EXIT
    KAGITABA_INTEROP_ARCHIVE="$interop/agiledump.age" go test -count=1 ./...
    # 手作業確認用の架空の保管庫も、手順書どおりに読めることを確かめる。
    go run ./tools/fixture "$interop/manual" >/dev/null
    swiftc "${swiftflags[@]}" Sources/Archive.swift Sources/Fields.swift Sources/Attachments.swift Sources/Clipboard.swift Sources/PasswordGenerator.swift Sources/ItemTemplate.swift Sources/Biometrics.swift Sources/Enrollment.swift Sources/Session.swift Sources/References.swift Sources/LoginOrigin.swift Sources/BrowserApproval.swift Sources/Frames.swift Sources/BrowserIdentity.swift Sources/BrowserLink.swift Sources/AppUpdate.swift Sources/AssistantGuide.swift Sources/SharedKey.swift Sources/SharedKeysModel.swift Sources/SharedVault.swift Sources/SharedRoster.swift Sources/SharedVaultStorage.swift Sources/SharedSigning.swift Sources/SharedImport.swift Tests/*.swift -o "$build/RoundTrip"
    "$build/RoundTrip" "$interop/agiledump.age" "$interop/kagitaba.age" "$interop/manual/手作業確認用.age"
fi
if [[ ${1:-} == fixture ]]; then
    # docs/manual-test.md で使う架空の保管庫を build/manual/ に作る。
    go run ./tools/fixture "$build/manual"
fi
