import Foundation

extension RoundTrip {
    // 共有保管庫の復号用の鍵を作り、控えから読み込み、公開鍵の一覧に宛てて暗号化したものを開く。
    // 鍵のフォルダは root の下に作り、利用者の ~/Library/Application Support/Kagitaba には触れない。
    static func checkSharedKeys(in root: URL) throws {
        let store = SharedKeyStore(root: root.appendingPathComponent("共有の鍵", isDirectory: true))
        let pass = Data("鍵を守る架空の合言葉".utf8)
        require(try store.keys().isEmpty, "最初は鍵がない")
        let key = try store.create(.x25519, passphrase: pass, now: Date(timeIntervalSince1970: 1_800_000_000)).0
        require(try store.keys() == [key], "作った鍵が一覧に出る")
        require(key.recipient.hasPrefix("age1") && key.fingerprint.count == 64, "公開鍵と fingerprint の形")
        require(key.displayFingerprint.split(separator: " ").map(\.count) == Array(repeating: 8, count: 8), "fingerprint の区切り")

        // 鍵のフォルダは自分だけが使える。
        var info = stat()
        for url in [store.root, store.root.appendingPathComponent("Shared"), store.directory] {
            require(lstat(url.path, &info) == 0 && info.st_mode & 0o777 == 0o700, "フォルダの権限: \(url.lastPathComponent)")
        }

        // 鍵のファイルは、age-keygen の出力と同じ形をパスフレーズで暗号化したもの。
        let file = try VaultFile.read(store.fileURL(for: key))
        let text = String(decoding: try VaultCodec.transform(1, file, pass), as: UTF8.self)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        require(lines.count == 4 && lines[0].hasPrefix("# created: ") && lines[1] == "# public key: \(key.recipient)"
                && lines[2].hasPrefix("AGE-SECRET-KEY-1") && lines[3].isEmpty, "鍵のファイルの中身")
        do { _ = try store.identity(of: key, passphrase: Data("誤り".utf8)); fatalError("誤ったパスフレーズで鍵を開けた") } catch VaultError.unlock {}

        // 2人に宛てて暗号化し、それぞれの鍵で開ける。宛先にない鍵では開けない。
        let other = SharedKeyStore(root: root.appendingPathComponent("別の人の鍵", isDirectory: true))
        let second = try other.create(.x25519, passphrase: pass).0
        let plain = Data("{\"kind\":\"header\",\"schema\":3}\n".utf8)
        let sealed = try VaultCodec.transform(7, plain, Data("\(key.recipient)\n\(second.recipient)".utf8))
        require(try VaultCodec.transform(8, sealed, store.identity(of: key, passphrase: pass)) == plain, "1人目の鍵で開く")
        require(try VaultCodec.transform(8, sealed, other.identity(of: second, passphrase: pass)) == plain, "2人目の鍵で開く")
        let third = try SharedKeyStore(root: root.appendingPathComponent("3人目の鍵", isDirectory: true)).create(.x25519, passphrase: pass).0
        let only = try VaultCodec.transform(7, plain, Data(third.recipient.utf8))
        do { _ = try VaultCodec.transform(8, only, store.identity(of: key, passphrase: pass)); fatalError("宛先にない鍵で開けた") } catch VaultError.unlock {}
        for list in ["", "\(key.recipient)\n\(key.recipient)", "age1invalid"] {
            do { _ = try VaultCodec.transform(7, plain, Data(list.utf8)); fatalError("不正な宛先で暗号化した: \(list)") } catch VaultError.seal {}
        }
        // パスフレーズ方式の保管庫は、復号用の鍵で開かない。
        let scrypt = try VaultCodec.transform(2, plain, pass)
        do { _ = try VaultCodec.transform(8, scrypt, store.identity(of: key, passphrase: pass)); fatalError("パスフレーズ方式を鍵で開けた") } catch VaultError.unlock {}

        // 控えを別の Mac で読み込む。同じ鍵はもう一度置かない。
        let moved = SharedKeyStore(root: root.appendingPathComponent("新しい Mac", isDirectory: true))
        let (imported, added, _) = try moved.importFile(file, passphrase: pass)
        require(try imported == key && added && moved.keys() == [key], "控えの読み込み")
        let again = try moved.importFile(file, passphrase: pass)
        require(again.0 == key && !again.added, "同じ鍵の読み込み")
        require(try VaultCodec.transform(8, sealed, moved.identity(of: key, passphrase: pass)) == plain, "読み込んだ鍵で開く")
        do { _ = try moved.importFile(file, passphrase: Data("誤り".utf8)); fatalError("誤ったパスフレーズで読み込んだ") } catch VaultError.unlock {}
        // 鍵の入っていないファイルは読み込まない。
        let notKey = try VaultCodec.transform(2, Data("鍵ではない\n".utf8), pass)
        do { _ = try moved.importFile(notKey, passphrase: pass); fatalError("鍵でないファイルを読み込んだ") } catch SharedKeyError.format {}
        // 空の中身は、操作 6 で新しい鍵を作らせずに拒む。
        do { _ = try moved.importFile(try VaultCodec.transform(2, Data(), pass), passphrase: pass); fatalError("空のファイルを読み込んだ") }
        catch SharedKeyError.format {}

        // 鍵のフォルダの同じ名前のファイルが壊れていれば、読み込み済みとは扱わない。
        let broken = SharedKeyStore(root: root.appendingPathComponent("壊れた鍵", isDirectory: true))
        _ = try broken.keys()
        try Data().write(to: broken.fileURL(for: key))
        do { _ = try broken.importFile(file, passphrase: pass); fatalError("壊れた鍵を読み込み済みとした") } catch SharedKeyError.existing {}

        // 控えは新しいファイルとして書き出し、同じ名前のファイルは上書きしない。
        let copy = root.appendingPathComponent("鍵の控え.age")
        do { try store.exportCopy(of: key, to: copy, passphrase: Data("誤り".utf8)); fatalError("誤ったパスフレーズで書き出した") }
        catch VaultError.unlock {}
        require(!FileManager.default.fileExists(atPath: copy.path), "確かめられない控えは作らない")
        try store.exportCopy(of: key, to: copy, passphrase: pass)
        require(try VaultFile.read(copy) == file, "控えの中身")
        do { try store.exportCopy(of: key, to: copy, passphrase: pass); fatalError("控えを上書きした") } catch VaultError.exists {}
        do { try store.exportCopy(of: key, to: root.appendingPathComponent(".kagitaba.lock"), passphrase: pass); fatalError("予約名に書いた") }
        catch VaultError.reservedName {}
        // 別の鍵を同じ名前で置いたファイルや、暗号化されていない鍵のファイルは書き出さない。
        try VaultFile.read(other.fileURL(for: second)).write(to: broken.fileURL(for: third))
        do { try broken.exportCopy(of: third, to: root.appendingPathComponent("別の鍵の控え.age"), passphrase: pass); fatalError("別の鍵を書き出した") }
        catch SharedKeyError.format {}
        try Data("AGE-SECRET-KEY-1\n".utf8).write(to: broken.fileURL(for: second))
        do { try broken.exportCopy(of: second, to: root.appendingPathComponent("平文の控え.age"), passphrase: pass); fatalError("平文を書き出した") }
        catch VaultError.unlock {}
        // 公開鍵の形でない名前や、ディレクトリは一覧に出さない。
        try Data().write(to: broken.directory.appendingPathComponent("age1invalid.age"))
        let folder = String(key.recipient.dropLast(1)) + (key.recipient.hasSuffix("q") ? "p" : "q") + ".age"
        try FileManager.default.createDirectory(at: broken.directory.appendingPathComponent(folder), withIntermediateDirectories: false)
        require(try Set(broken.keys()) == [key, second, third], "鍵の一覧の検査")

        // 担当者に渡す文字列。
        let member = try JSONSerialization.jsonObject(with: Data(key.memberString(name: "架空 太郎", email: "taro@example.org").utf8)) as? [String: String]
        require(member == ["format": "kagitaba-member-1", "name": "架空 太郎", "email": "taro@example.org", "recipient": key.recipient], "公開鍵の文字列")

        // 自分だけが使えないフォルダには置かない。
        let loose = root.appendingPathComponent("緩いフォルダ", isDirectory: true)
        try FileManager.default.createDirectory(at: loose, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        do { _ = try SharedKeyStore(root: loose).create(.x25519, passphrase: pass); fatalError("緩いフォルダに鍵を置いた") } catch SharedKeyError.directory {}
        print("共有保管庫の鍵の作成、控えの読み込み、宛先の一覧での暗号化と復号を確認しました。")
    }
}
