import Foundation
import CryptoKit

/// 試験で使う復号用の鍵をメモリにだけ置く。
struct SharedTestKey {
    let identity: Data
    let recipient: String

    init() throws {
        let pair = try VaultCodec.transform(6, Data(), Data("x25519".utf8)).split(separator: 0x0A)
        identity = Data(pair[0])
        recipient = String(decoding: pair[1], as: UTF8.self)
    }

    var badChecksum: String { String(recipient.dropLast()) + (recipient.last == "q" ? "p" : "q") }
}

extension RoundTrip {
    static func checkSharedMember() throws {
        let pair = try SharedTestKey()
        let recipient = pair.recipient, key = SharedKey(recipient: recipient)
        let signing = P256.Signing.PrivateKey().publicKey.x963Representation
        let name = "架空の担当者", email = "a@example.org"
        let parse = SharedMemberInvitation.parse
        for publicKey in [nil, signing] {
            let text = key.memberString(name: name, email: email, signingKey: publicKey)
            require(try parse(" \r\n" + text + "\n ") == SharedMemberInvitation(name: name, email: email, recipient: recipient, signingKey: publicKey),
                    "閲覧者と編集者の文字列を読み戻す")
        }
        require(try parse(" " + recipient + "\n") == SharedMemberInvitation(name: nil, email: nil, recipient: recipient, signingKey: nil),
                "公開鍵だけでも受け付ける")
        func rejects(_ text: String, _ reason: String) throws {
            do { _ = try parse(text); fatalError(reason) } catch is SharedKeyError {}
        }

        let viewer = key.memberString(name: name, email: "")
        require(try parse(viewer).email == "", "空のメールアドレスを受け付ける")
        let limit = key.memberString(name: String(repeating: "名", count: 128), email: String(repeating: "字", count: 320))
        let padded = limit + String(repeating: " ", count: 8192 - limit.utf8.count)
        require(try parse(padded).name?.count == 128, "入力、名前、メールアドレスの上限ちょうどを受け付ける")
        try rejects(padded + " ", "8 KiB を超えた入力を受け付けた")
        try rejects(key.memberString(name: "　 ", email: email), "空白だけの名前を受け付けた")
        try rejects(key.memberString(name: String(repeating: "名", count: 129), email: email), "129文字の名前を受け付けた")
        try rejects(key.memberString(name: name, email: String(repeating: "字", count: 321)), "321文字のメールアドレスを受け付けた")
        for control in ["\n", "\r", "\t", "\u{0}", "\u{7f}", "\u{2028}", "\u{061c}", "\u{200f}", "\u{202e}", "\u{2066}"] {
            try rejects(key.memberString(name: name + control, email: email), "名前に改行か制御文字を受け付けた")
            try rejects(key.memberString(name: name, email: control + email), "メールアドレスに改行か制御文字を受け付けた")
        }

        require(SharedKey.isRecipient(pair.badChecksum), "チェックサムだけを変える")
        try rejects(pair.badChecksum, "チェックサムの違う公開鍵を受け付けた")
        try rejects(viewer.replacingOccurrences(of: recipient, with: pair.badChecksum), "JSON でチェックサムの違う公開鍵を受け付けた")
        try rejects(viewer.replacingOccurrences(of: "member-1", with: "member-2"), "未知の形式を受け付けた")
        try rejects(viewer.replacingOccurrences(of: "\"email\":\"\",", with: ""), "メールアドレスのない JSON を受け付けた")
        try rejects(viewer.replacingOccurrences(of: "\"\(name)\"", with: "1"), "文字列以外の名前を受け付けた")
        try rejects(viewer + "\n" + recipient, "2人分の入力を受け付けた")
        try rejects("{\n" + viewer.dropFirst(), "複数行の JSON を受け付けた")
        try rejects("公開鍵 " + recipient, "入力の途中の公開鍵を受け付けた")
        for extra in [#""id":"A""#, #""role":"editor""#, #""signing_key":null"#, #""signing_key":true"#, #""signing_key":"*""#] {
            try rejects(viewer.dropLast() + "," + extra + "}", "未知のキーか不正な署名用の鍵を受け付けた")
        }
        for bad in [signing.dropLast(), Data([4]) + Data(repeating: 0, count: 64)] {
            try rejects(key.memberString(name: name, email: email, signingKey: bad), "長さか座標が不正な署名用の鍵を受け付けた")
        }
        // 末尾のパディングに当たる2ビットだけを変える。
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
        let encoded = signing.base64EncodedString()
        let index = alphabet.firstIndex(of: encoded.dropLast().last!)!
        let changed = encoded.dropLast(2) + String(alphabet[index + 1]) + "="
        let editor = key.memberString(name: name, email: email, signingKey: signing)
        try rejects(editor.replacingOccurrences(of: encoded, with: changed), "再符号化で変わる Base64 を受け付けた")

        let secret = String(decoding: pair.identity, as: UTF8.self)
        for input in [secret, "# public key: \(recipient)\n" + secret] {
            do { _ = try parse(input); fatalError("秘密鍵を受け付けた") }
            catch SharedKeyError.secret {
                let message = SharedKeyError.secret.localizedDescription
                require(message.contains("秘密鍵") && !message.contains(secret), "秘密鍵を含めずに誤りを伝える")
            }
        }
    }
}
