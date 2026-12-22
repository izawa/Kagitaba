import Foundation
import CryptoKit
import Darwin

/// 自分だけが使えるフォルダ。
enum PrivateDirectory {
    /// url が自分の所有のディレクトリ（シンボリックリンクでない）で、権限が 0700 で、許可の ACL がないことを確かめる。なければ作る。
    static func prepare(_ url: URL) -> Bool {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            guard errno == ENOENT, mkdir(url.path, 0o700) == 0, lstat(url.path, &info) == 0 else { return false }
        }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(), info.st_mode & 0o777 == 0o700 else { return false }
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return !VaultFile.aclAllows(fd)
    }
}

/// 自分だけが使えるフォルダに置く、小さなファイル。
enum PrivateFile {
    /// 自分の所有で権限が 0600 の通常のファイルだけを読む。ファイルがなければ nil。
    static func read(_ url: URL, limit: Int) throws -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw VaultError.unreadable
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_uid == getuid(), info.st_mode & 0o777 == 0o600, !VaultFile.aclAllows(fd),
              info.st_size > 0, info.st_size <= limit,
              let data = try? file.read(upToCount: Int(info.st_size) + 1), data.count == info.st_size
        else { throw VaultError.unreadable }
        return data
    }

    /// 一時ファイルに書いて同期してから、名前を付ける。途中で止まっても、書きかけのファイルをその名前で残さない。
    /// replacing が偽なら、同じ名前のファイルを上書きせずに VaultError.exists を投げる。
    static func write(_ data: Data, to url: URL, replacing: Bool) throws {
        let folder = url.deletingLastPathComponent()
        let tmp = folder.appendingPathComponent(".\(UUID().uuidString).partial")
        defer { unlink(tmp.path) }
        try AttachmentFile.writeNewFile(at: tmp) { file in
            try file.write(contentsOf: data)
            try file.synchronize()
        }
        guard (replacing ? rename(tmp.path, url.path) : link(tmp.path, url.path)) == 0 else {
            throw errno == EEXIST ? VaultError.exists : VaultError.write
        }
        let dir = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard dir >= 0 else { throw VaultError.write }
        defer { close(dir) }
        guard fsync(dir) == 0 else { throw VaultError.write }
    }
}

enum SharedFingerprint {
    static func hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func display(_ fingerprint: String) -> String {
        let hex = Array(fingerprint)
        return stride(from: 0, to: hex.count, by: 8).map { String(hex[$0..<min($0 + 8, hex.count)]) }.joined(separator: " ")
    }
}

/// 復号用の鍵の種類。1つの保管庫の宛先は、全員が同じ種類の鍵を使う（age は、混ざった宛先を拒む）。
enum SharedKeyKind: CaseIterable, Sendable {
    /// ML-KEM-768 と X25519 を組み合わせた、量子耐性の鍵（age1pq1…）。
    case postQuantum
    case x25519

    /// 公開鍵の先頭。Bech32 の区切りの「1」は続きの58文字に現れないので、X25519 の公開鍵が age1pq1 で始まることはない。
    fileprivate var prefix: String { self == .postQuantum ? "age1pq1" : "age1" }
    /// 公開鍵の先頭のあとに続く、Bech32 の文字の数。
    fileprivate var length: Int { self == .postQuantum ? 1952 : 58 }
    /// Bridge の操作 6 に渡す名前。
    fileprivate var bridgeName: String { self == .postQuantum ? "pq" : "x25519" }
    /// age のヘッダーの、区間の種類。
    var stanza: String { self == .postQuantum ? "mlkem768x25519" : "X25519" }
    /// GUI に出す名前。
    var title: String { self == .postQuantum ? "量子耐性" : "X25519" }
    var keyName: String { self == .postQuantum ? "量子耐性の鍵" : "X25519 の鍵" }
}

/// 共有用の保管庫を開く、自分の復号用の鍵の公開鍵の側。秘密鍵はファイルの中にだけ置き、この型には持たない。
/// 形と置き場所は docs/sharing.md の「鍵」のとおり。
struct SharedKey: Identifiable, Hashable, Sendable {
    /// 公開鍵（age1… か age1pq1…）。
    let recipient: String
    var id: String { recipient }
    var kind: SharedKeyKind { Self.kind(of: recipient) ?? .x25519 }

    /// 公開鍵の種類。公開鍵の形でなければ nil。チェックサムは、暗号化するときに age が確かめる。
    static func kind(of text: String) -> SharedKeyKind? {
        let bech32 = Set("qpzry9x8gf2tvdw0s3jn54khce6mua7l".utf8)
        return SharedKeyKind.allCases.first { kind in
            text.hasPrefix(kind.prefix) && text.utf8.count == kind.prefix.utf8.count + kind.length
                && text.utf8.dropFirst(kind.prefix.utf8.count).allSatisfy(bech32.contains)
        }
    }

    static func isRecipient(_ text: String) -> Bool { kind(of: text) != nil }

    /// 鍵のフォルダに置くファイルの、拡張子を除いた名前。
    /// 量子耐性の公開鍵はファイル名の上限（255バイト）を超えるので、fingerprint を使う。
    var fileStem: String { kind == .postQuantum ? Self.hashedPrefix + fingerprint : recipient }
    static let hashedPrefix = "pq-"

    /// 保存時と同じ方法で短いデータを暗号化し、チェックサムも確かめる。
    static func validateRecipient(_ text: String) throws {
        if text.hasPrefix("AGE-SECRET-KEY-") { throw SharedKeyError.secret }
        guard isRecipient(text), (try? VaultCodec.transform(7, Data([0]), Data(text.utf8))) != nil else {
            throw SharedKeyError.recipient
        }
    }

    /// fingerprint。公開鍵の文字列の UTF-8 のバイト列の SHA-256 を、16進数の小文字で書いたもの。
    var fingerprint: String { SharedFingerprint.hex(Data(recipient.utf8)) }

    /// GUI に出す fingerprint。8桁ずつ空白で区切る。
    var displayFingerprint: String { SharedFingerprint.display(fingerprint) }

    /// 担当者に渡す1行の JSON を作る。閲覧者の場合は署名用の公開鍵を省く。
    func memberString(name: String, email: String, signingKey: Data? = nil) -> String {
        struct Member: Encodable {
            let format, name, email, recipient: String
            let signing_key: Data?
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let member = Member(format: SharedMemberInvitation.format, name: name, email: email, recipient: recipient, signing_key: signingKey)
        let data = (try? encoder.encode(member)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

/// メンバーから受け取る文字列。ID と役割は受け取らず、名簿を編集するときに決める。
struct SharedMemberInvitation: Equatable, Sendable {
    fileprivate static let format = "kagitaba-member-1"
    let name: String?
    let email: String?
    let recipient: String
    let signingKey: Data?

    static func parse(_ text: String) throws -> Self {
        guard text.utf8.count <= 8 * 1024 else { throw SharedKeyError.tooLong }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // age-keygen の出力には秘密鍵の前に注釈が付く。
        if line.split(whereSeparator: \.isNewline).contains(where: { $0.hasPrefix("AGE-SECRET-KEY-") }) {
            throw SharedKeyError.secret
        }
        guard isSingleLine(line) else { throw SharedKeyError.invitation }
        if line.hasPrefix("age1") {
            try SharedKey.validateRecipient(line)
            return Self(name: nil, email: nil, recipient: line, signingKey: nil)
        }
        guard let fields = try? JSONDecoder().decode([String: String].self, from: Data(line.utf8)),
              Set(fields.keys).isSubset(of: ["format", "name", "email", "recipient", "signing_key"]),
              fields["format"] == format, let name = fields["name"],
              let email = fields["email"], let recipient = fields["recipient"] else { throw SharedKeyError.invitation }
        try validateContact(name: name, email: email)
        try SharedKey.validateRecipient(recipient)
        let key = try fields["signing_key"].map { encoded in
            guard let raw = Data(base64Encoded: encoded), raw.base64EncodedString() == encoded else {
                throw SharedKeyError.signingKey
            }
            try validateSigningKey(raw)
            return raw
        }
        return Self(name: name, email: email, recipient: recipient, signingKey: key)
    }

    static func validateContact(name: String, email: String) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 128, isSingleLine(name)
        else { throw SharedKeyError.name }
        guard email.count <= 320, isSingleLine(email) else { throw SharedKeyError.email }
    }

    static func validateSigningKey(_ raw: Data) throws {
        guard raw.count == 65, let key = try? P256.Signing.PublicKey(x963Representation: raw),
              key.x963Representation == raw else { throw SharedKeyError.signingKey }
    }

    /// 改行、制御文字、双方向制御文字を含まない。名簿の名前や ID を GUI の1行に出すときに、偽の行を作らせない。
    static func isSingleLine(_ text: String) -> Bool {
        !text.unicodeScalars.contains {
            $0.properties.generalCategory == .control || $0.properties.isBidiControl || CharacterSet.newlines.contains($0)
        }
    }
}

enum SharedKeyError: LocalizedError {
    case directory, format, existing
    case invitation, tooLong, name, email, secret, recipient, signingKey
    var errorDescription: String? {
        switch self {
        case .invitation: return "メンバーの文字列を読み取れません。Kagitaba でコピーした文字列か、公開鍵（age1…）を1人分だけ貼り付けてください。"
        case .tooLong: return "メンバーの文字列が 8 KiB を超えています。"
        case .name: return "名前を1〜128文字で入力してください。空白だけの名前や、改行、制御文字は使えません。"
        case .email: return "メールアドレスを320文字以内で入力してください。改行や制御文字は使えません。"
        case .secret: return "秘密鍵が貼り付けられました。秘密鍵は人に渡さず、公開鍵（age1…）を貼り付けてください。"
        case .recipient: return "復号用の公開鍵が正しくありません。公開鍵（age1…）を確かめてください。"
        case .signingKey: return "署名用の公開鍵が正しくありません。編集者として参加するための文字列を確かめてください。"
        case .directory: return "鍵のフォルダ（~/Library/Application Support/Kagitaba/Shared/Keys）が、自分だけが使えるフォルダになっていません。"
        case .format: return "このファイルには、復号用の鍵（AGE-SECRET-KEY-…）が1つだけ入っていません。"
        case .existing: return "同じ公開鍵の鍵のファイルが鍵のフォルダにありますが、このパスフレーズで開けないか、中身が違います。鍵のフォルダのファイルを別の場所に移してから、読み込み直してください。"
        }
    }
}

/// 復号用の鍵のファイルを置くフォルダ。ファイルは、age-keygen の出力と同じ形の文字列を、本人のパスフレーズで
/// age（パスフレーズ方式）暗号化したもの。標準の `age -d -i <鍵のファイル> <保管庫>` で、そのまま使える。
/// パスフレーズなしで一覧を出せるよう、X25519 の鍵は「公開鍵.age」に置く。量子耐性の鍵は「pq-fingerprint.age」に置き、
/// 公開鍵を書いた「pq-fingerprint.pub」を添える。
struct SharedKeyStore: Sendable {
    /// Kagitaba のフォルダ。鍵は、その下の Shared/Keys に置く。試験では差し替える。
    let root: URL
    var directory: URL { root.appendingPathComponent("Shared/Keys", isDirectory: true) }

    init(root: URL = BrowserLink.defaultDirectory) { self.root = root }

    func fileURL(for key: SharedKey) -> URL { directory.appendingPathComponent(key.fileStem + ".age") }
    private func publicKeyURL(stem: String) -> URL { directory.appendingPathComponent(stem + ".pub") }

    /// 鍵のフォルダまでの各フォルダが、自分だけが使えるフォルダであることを確かめる。なければ作る。
    func ready() throws {
        guard [root, root.appendingPathComponent("Shared", isDirectory: true), directory].allSatisfy(PrivateDirectory.prepare) else {
            throw SharedKeyError.directory
        }
    }

    /// 置いてある鍵の一覧。名前が鍵のファイルの形でないものと、通常のファイルでないものは無視する。
    func keys() throws -> [SharedKey] { try list().keys }

    /// 公開鍵のファイル（.pub）がないか、中身が違うために、一覧に出せない量子耐性の鍵のファイルの名前。
    /// 鍵のファイルを読み込み直すと、公開鍵のファイルが作り直される。
    func unlistedFiles() throws -> [String] { try list().unlisted }

    private func list() throws -> (keys: [SharedKey], unlisted: [String]) {
        try ready()
        var keys: [SharedKey] = [], unlisted: [String] = []
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) where name.hasSuffix(".age") {
            let stem = String(name.dropLast(4))
            var info = stat()
            guard lstat(directory.appendingPathComponent(name).path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
            if SharedKey.kind(of: stem) == .x25519 {
                keys.append(SharedKey(recipient: stem))
            } else if stem.hasPrefix(SharedKey.hashedPrefix) {
                if let key = publicKey(stem: stem) { keys.append(key) } else { unlisted.append(name) }
            }
        }
        return (keys.sorted { $0.recipient < $1.recipient }, unlisted.sorted())
    }

    /// 公開鍵のファイルを読む。中身の fingerprint がファイル名と違えば使わない。
    private func publicKey(stem: String) -> SharedKey? {
        guard let data = try? PrivateFile.read(publicKeyURL(stem: stem), limit: 4096), data.last == 0x0A else { return nil }
        let key = SharedKey(recipient: String(decoding: data.dropLast(), as: UTF8.self))
        return SharedKey.isRecipient(key.recipient) && key.fileStem == stem ? key : nil
    }

    /// 量子耐性の鍵の公開鍵のファイルを、なければ作り、中身が違えば書き直す。
    private func writePublicKey(_ key: SharedKey) throws {
        guard key.kind == .postQuantum, publicKey(stem: key.fileStem) != key else { return }
        try PrivateFile.write(Data((key.recipient + "\n").utf8), to: publicKeyURL(stem: key.fileStem), replacing: true)
    }

    /// 新しい鍵の組を作り、パスフレーズで暗号化して置く。戻り値の2つ目は、ディスクとの同期に成功したかどうか。
    func create(_ kind: SharedKeyKind, passphrase: Data, now: Date = Date()) throws -> (SharedKey, synced: Bool) {
        let pair = try VaultCodec.transform(6, Data(), Data(kind.bridgeName.utf8))
        guard let newline = pair.firstIndex(of: 0x0A) else { throw SharedKeyError.format }
        let key = SharedKey(recipient: String(decoding: pair[(newline + 1)...], as: UTF8.self))
        return (key, try store(identity: pair[..<newline], key: key, passphrase: passphrase, now: now))
    }

    /// 鍵のファイル（Kagitaba の控えか、age-keygen の出力をパスフレーズで暗号化したもの）を復号し、このフォルダに置く。
    /// 同じ公開鍵の鍵がすでにあり、同じパスフレーズで開けて中身も同じなら、置き直さない（added が偽）。
    /// 公開鍵のファイルが欠けて一覧に出ていなかった鍵は、公開鍵のファイルだけを作り直す（added が真）。
    func importFile(_ encrypted: Data, passphrase: Data, now: Date = Date()) throws -> (SharedKey, added: Bool, synced: Bool) {
        let text = try VaultCodec.transform(1, encrypted, passphrase)
        let key = try Self.key(of: text)
        let listed = try keys().contains(key)
        var info = stat()
        if lstat(fileURL(for: key).path, &info) == 0 {
            guard (try? identity(of: key, passphrase: passphrase)) != nil else { throw SharedKeyError.existing }
            try writePublicKey(key)
            return (key, !listed, true)
        }
        // 注釈の行やほかの行を持ち込まないよう、秘密鍵の行だけを取り出して書き直す。
        guard let line = text.split(separator: 0x0A).first(where: { $0.starts(with: Data("AGE-SECRET-KEY-".utf8)) }) else {
            throw SharedKeyError.format
        }
        return (key, true, try store(identity: line, key: key, passphrase: passphrase, now: now))
    }

    /// 鍵のファイルを、パスフレーズで復号して秘密鍵の文字列を返す。
    func identity(of key: SharedKey, passphrase: Data) throws -> Data {
        try ready()
        let text = try VaultCodec.transform(1, try VaultFile.read(fileURL(for: key)), passphrase)
        guard try Self.key(of: text) == key else { throw SharedKeyError.format }
        return text
    }

    /// 鍵のファイルを、選んだ場所に新しいファイルとして写す。中身はパスフレーズで暗号化したままである。
    /// 写すバイト列そのものをパスフレーズで開き、同じ公開鍵の鍵であることを確かめてから書く（控えから戻せることを保証する）。
    /// USB メモリ（exFAT など）にも書けるよう、ハードリンクを使わずに書く。
    func exportCopy(of key: SharedKey, to target: URL, passphrase: Data) throws {
        try ready()
        let data = try VaultFile.read(fileURL(for: key))
        guard try Self.key(of: VaultCodec.transform(1, data, passphrase)) == key else { throw SharedKeyError.format }
        try AttachmentFile.writeNewFile(at: target) { file in
            try file.write(contentsOf: data)
            try file.synchronize()
        }
    }

    /// 秘密鍵の文字列から公開鍵を求める。空の文字列は、操作 6 では鍵の作成になるので先に拒む。
    private static func key(of text: Data) throws -> SharedKey {
        guard !text.isEmpty, let recipient = try? VaultCodec.transform(6, text) else { throw SharedKeyError.format }
        return SharedKey(recipient: String(decoding: recipient, as: UTF8.self))
    }

    private func store(identity: Data, key: SharedKey, passphrase: Data, now: Date) throws -> Bool {
        try ready()
        let created = ISO8601DateFormatter.string(from: now, timeZone: .current, formatOptions: [.withInternetDateTime])
        var text = Data("# created: \(created)\n# public key: \(key.recipient)\n".utf8)
        text.append(identity)
        text.append(0x0A)
        defer { text.resetBytes(in: 0..<text.count) }
        // 公開鍵のファイルを先に置く。途中で止まっても、残るのは使われない公開鍵のファイルだけで、一覧に出ない鍵はできない。
        try writePublicKey(key)
        return try VaultFile.write(try VaultCodec.transform(2, text, passphrase), to: fileURL(for: key), expected: nil).synced
    }
}
