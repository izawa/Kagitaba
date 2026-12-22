import CryptoKit
import Darwin
import Foundation

extension RoundTrip {
    static func checkSharedSigning(in root: URL) throws {
        let keys = SharedKeyStore(root: root.appendingPathComponent("署名の試験", isDirectory: true))
        let pass = Data("架空の鍵のパスフレーズ".utf8)
        let key = try keys.create(.x25519, passphrase: pass).0
        let other = SharedKey(recipient: "age1" + String(repeating: "p", count: 58))
        let memory = SharedSigningStore.memory()
        require(memory.available(), "メモリ上で署名用の鍵を作れる")
        require(try memory.load(key) == nil, "初めは署名用の鍵がない")
        let signer = try memory.create(key)
        do { _ = try memory.create(key); fatalError("同じ復号用の鍵に署名用の鍵を2つ作った") }
        catch SharedSigningError.existing {}
        require(try memory.load(key)?.publicKey == signer.publicKey, "作った鍵を読み直せる")
        require(try memory.load(other) == nil, "別の復号用の鍵では読み込めない")
        require(try memory.create(other).publicKey != signer.publicKey, "復号用の鍵ごとに異なる署名用の鍵を作る")

        let message = Data("署名する前のメッセージ".utf8)
        let raw = try signer.sign(message)
        require(signer.publicKey.count == 65 && raw.count == 64, "公開鍵は65バイトで署名は64バイトになる")
        let publicKey = try P256.Signing.PublicKey(x963Representation: signer.publicKey)
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: raw)
        require(publicKey.isValidSignature(signature, for: message), "元のメッセージで署名を検証できる")
        require(!publicKey.isValidSignature(signature, for: message + [0]), "異なるメッセージの署名を拒む")

        let hex = SharedVault.hex(SHA256.hash(data: signer.publicKey))
        require(SharedSigner.fingerprint(signer.publicKey) == hex, "X9.63 形式の公開鍵から fingerprint を計算する")
        let groups = SharedSigner.displayFingerprint(signer.publicKey).split(separator: " ")
        require(groups.map(\.count) == Array(repeating: 8, count: 8) && groups.joined() == hex, "fingerprint を8桁ずつ区切る")
        let viewer = key.memberString(name: "架空", email: "a@example.org")
        require(viewer == #"{"email":"a@example.org","format":"kagitaba-member-1","name":"架空","recipient":"\#(key.recipient)"}"#,
                "閲覧者用の文字列は変わらない")
        let editor = key.memberString(name: "架空", email: "a@example.org", signingKey: signer.publicKey)
        let member = try JSONSerialization.jsonObject(with: Data(editor.utf8)) as? [String: String]
        require(member == ["email": "a@example.org", "format": "kagitaba-member-1", "name": "架空",
                           "recipient": key.recipient, "signing_key": signer.publicKey.base64EncodedString()],
                "編集者用の文字列には Base64 の署名用の公開鍵も含まれる")

        // ファイルがなければ、Secure Enclave に問い合わせる前に nil が返る。
        let enclave = SharedSigningStore.secureEnclave(root: keys.root)
        require(try enclave.load(key) == nil, "署名用のファイルがなければ鍵を作らない")
        // ファイルには試験用の値だけを書き、対応する鍵はメモリに残す。
        let token = Data("試験用の鍵を識別する値".utf8)
        let files = SharedSigningStore.files(root: keys.root, available: { true }, generate: { (signer, token) },
                                             restore: { data in
            guard data == token else { throw SharedSigningError.read }
            return signer
        })
        let url = keys.directory.appendingPathComponent(key.recipient + ".signing")
        let original = try VaultFile.read(keys.fileURL(for: key))
        require(try files.create(key).publicKey == signer.publicKey, "署名用のファイルを作る")
        var info = stat()
        require(lstat(url.path, &info) == 0 && info.st_mode & 0o777 == 0o600, "署名用のファイルの権限を0600にする")
        require(try files.load(key)?.publicKey == signer.publicKey, "保存した値で署名用の鍵を読み直せる")
        do { _ = try files.create(key); fatalError("署名用のファイルを上書きした") }
        catch SharedSigningError.existing {}
        require(try VaultFile.read(url) == token, "既存のファイルの中身は変わらない")
        let copy = root.appendingPathComponent("復号用だけの控え.age")
        try keys.exportCopy(of: key, to: copy, passphrase: pass)
        require(try VaultFile.read(copy) == original, "控えには復号用の鍵だけが含まれる")

        // 作成の途中で同名のファイルが置かれても、そのファイルを残す。
        let otherURL = keys.directory.appendingPathComponent(other.recipient + ".signing")
        let race = SharedSigningStore.files(root: keys.root, available: { true }, generate: {
            try AttachmentFile.writeNewFile(at: otherURL) { try $0.write(contentsOf: Data([1])) }
            return (signer, token)
        }, restore: { _ in fatalError("作成時に鍵を読み込んだ") })
        do { _ = try race.create(other); fatalError("作成中に置かれたファイルを上書きした") }
        catch SharedSigningError.existing {}
        require(try VaultFile.read(otherURL) == Data([1]), "先に置かれたファイルが残る")
        require(try keys.keys() == [key], "署名用のファイルだけがある鍵は復号用の一覧に出ない")
        do { _ = try files.load(other); fatalError("壊れた鍵を読み込めたか、鍵がないと判定した") }
        catch SharedSigningError.read {}
        do { _ = try files.create(other); fatalError("壊れた鍵を置き換えた") }
        catch SharedSigningError.existing {}

        try FileManager.default.removeItem(at: otherURL)
        try FileManager.default.createSymbolicLink(at: otherURL, withDestinationURL: url)
        do { _ = try files.load(other); fatalError("シンボリックリンクをたどった") }
        catch SharedSigningError.read {}
        do { _ = try files.create(other); fatalError("シンボリックリンクを置き換えた") }
        catch SharedSigningError.existing {}
        require(chmod(url.path, 0o644) == 0, "試験用のファイルの権限を変更する")
        do { _ = try files.load(key); fatalError("ほかの利用者も読めるファイルから鍵を読み込んだ") }
        catch SharedSigningError.read {}
        do { _ = try files.create(SharedKey(recipient: "../invalid")); fatalError("公開鍵の形式でない名前で保存した") }
        catch SharedSigningError.invalidRecipient {}
        let unavailable = SharedSigningStore.files(root: keys.root, available: { false },
                                                   generate: { fatalError("署名用の鍵を作ろうとした") },
                                                   restore: { _ in fatalError("署名用の鍵を復元しようとした") })
        do { _ = try unavailable.create(key); fatalError("利用できない署名用の鍵を作った") }
        catch SharedSigningError.unavailable {}
        // Secure Enclave のある Mac では、試験用のフォルダに実際に鍵を作り、読み直して署名を検証する。
        if SecureEnclave.isAvailable {
            let fresh = try keys.create(.x25519, passphrase: pass).0
            let created = try enclave.create(fresh)
            let reloaded = try enclave.load(fresh)
            let signed = try reloaded!.sign(message)
            let key = try P256.Signing.PublicKey(x963Representation: created.publicKey)
            let signature = try P256.Signing.ECDSASignature(rawRepresentation: signed)
            require(reloaded?.publicKey == created.publicKey && key.isValidSignature(signature, for: message),
                    "Secure Enclave の鍵を読み直して署名できる")
        } else {
            print("この Mac には Secure Enclave がないので、実際の鍵での試験を省きました。")
        }
        print("共有保管庫の署名用の鍵、fingerprint、メンバーの文字列、鍵のファイルの保存と読み込みを確認しました。")
    }
}
