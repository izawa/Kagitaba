#!/bin/bash
# Chrome 拡張機能の手作業の確認（docs/manual-test.md の16節）に使うものを build/browser-check/ に作る。
#   - 自己署名の証明書（localhost、none.localhost、legacy.localhost、127.0.0.1）と、HTTPS のページ（server.py）
#   - 架空のログイン項目5件の保管庫（パスフレーズは「結合確認用の架空の合言葉」）
# 前もって ./build.sh を実行しておく（Go のブリッジ build/lib/kagitaba.a を使う）。
set -euo pipefail
cd "$(dirname "$0")/../.."
out="$PWD/build/browser-check"
mkdir -p "$out"
export TMPDIR="$PWD/build/tmp" CLANG_MODULE_CACHE_PATH="$PWD/build/cache/clang" MACOSX_DEPLOYMENT_TARGET=14.0
[[ -f "$out/cert.pem" ]] || openssl req -x509 -newkey rsa:2048 -nodes -keyout "$out/key.pem" -out "$out/cert.pem" -days 30 \
    -subj "/CN=localhost" -addext "subjectAltName=DNS:localhost,DNS:none.localhost,DNS:legacy.localhost,IP:127.0.0.1" 2>/dev/null
cp tools/browser-check/server.py "$out/server.py"
# Sources は ./build.sh test の試験のビルドと同じ一覧にする（VaultDocument が共有用の型にも依存するため）。
swiftc -swift-version 5 -target "$(uname -m)-apple-macosx14.0" -parse-as-library -module-cache-path "$PWD/build/cache/swift" \
    -import-objc-header build/lib/kagitaba.h build/lib/kagitaba.a -framework Security -framework CoreFoundation -framework AppKit \
    -framework SwiftUI -framework LocalAuthentication \
    Sources/Archive.swift Sources/Fields.swift Sources/Attachments.swift Sources/Clipboard.swift \
    Sources/PasswordGenerator.swift Sources/ItemTemplate.swift Sources/Biometrics.swift \
    Sources/Enrollment.swift Sources/Session.swift Sources/References.swift Sources/LoginOrigin.swift \
    Sources/BrowserApproval.swift Sources/Frames.swift Sources/BrowserIdentity.swift Sources/BrowserLink.swift \
    Sources/AppUpdate.swift Sources/AssistantGuide.swift Sources/SharedKey.swift Sources/SharedKeysModel.swift \
    Sources/SharedVault.swift Sources/SharedRoster.swift Sources/SharedVaultStorage.swift \
    Sources/SharedSigning.swift Sources/SharedImport.swift tools/browser-check/MakeVault.swift -o "$out/makevault"
rm -f "$out/結合確認用.age"
"$out/makevault" "$out/結合確認用.age"
echo "作りました：$out（ページは python3 $out/server.py で https://localhost:8443/ に出る）"
