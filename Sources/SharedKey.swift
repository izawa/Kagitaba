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

enum SharedFingerprint {
    static func hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func display(_ fingerprint: String) -> String {
        let hex = Array(fingerprint)
        return stride(from: 0, to: hex.count, by: 8).map { String(hex[$0..<min($0 + 8, hex.count)]) }.joined(separator: " ")
    }
}

/// 共有用の保管庫を開く、自分の復号用の鍵（X25519）の公開鍵の側。秘密鍵はファイルの中にだけ置き、この型には持たない。
/// 形と置き場所は docs/sharing.md の「鍵」のとおり。
struct SharedKey: Identifiable, Hashable, Sendable {
    /// 公開鍵（age1…）。
    let recipient: String
    var id: String { recipient }

    /// age の X25519 の公開鍵の形（age1 と Bech32 の58文字）か。チェックサムは、暗号化するときに age が確かめる。
    static func isRecipient(_ text: String) -> Bool {
        let bech32 = Set("qpzry9x8gf2tvdw0s3jn54khce6mua7l".utf8)
        return text.hasPrefix("age1") && text.utf8.count == 62 && text.utf8.dropFirst(4).allSatisfy(bech32.contains)
    }

    /// 保存時と同じ方法で短いデータを暗号化し、チェックサムも確かめる。
    static func validateRecipient(_ text: String) throws {
        if text.hasPrefix("AGE-SECRET-KEY-") { throw SharedKeyError.secret }
        guard isRecipient(text), (try? VaultCodec.transform(7, Data([0]), Data(text.utf8))) != nil else {
            throw SharedKeyError.recipient
        }
    }

    /// fingerprint。公開鍵の文字列（age1…）の UTF-8 のバイト列の SHA-256 を、16進数の小文字で書いたもの。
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
        case .format: return "このファイルには、復号用の鍵（AGE-SECRET-KEY-1…）が1つだけ入っていません。"
        case .existing: return "同じ公開鍵の鍵のファイルが鍵のフォルダにありますが、このパスフレーズで開けないか、中身が違います。鍵のフォルダのファイルを別の場所に移してから、読み込み直してください。"
        }
    }
}

/// 復号用の鍵のファイルを置くフォルダ。ファイルは、age-keygen の出力と同じ形の文字列を、本人のパスフレーズで
/// age（パスフレーズ方式）暗号化したもの。標準の `age -d -i <鍵のファイル> <保管庫>` で、そのまま使える。
/// ファイル名は「公開鍵.age」とし、パスフレーズなしで一覧を出せるようにする。
struct SharedKeyStore: Sendable {
    /// Kagitaba のフォルダ。鍵は、その下の Shared/Keys に置く。試験では差し替える。
    let root: URL
    var directory: URL { root.appendingPathComponent("Shared/Keys", isDirectory: true) }

    init(root: URL = BrowserLink.defaultDirectory) { self.root = root }

    func fileURL(for key: SharedKey) -> URL { directory.appendingPathComponent(key.recipient + ".age") }

    /// 鍵のフォルダまでの各フォルダが、自分だけが使えるフォルダであることを確かめる。なければ作る。
    func ready() throws {
        guard [root, root.appendingPathComponent("Shared", isDirectory: true), directory].allSatisfy(PrivateDirectory.prepare) else {
            throw SharedKeyError.directory
        }
    }

    /// 置いてある鍵の一覧。名前が公開鍵の形（age1 と Bech32 の58文字）でないものと、通常のファイルでないものは無視する。
    func keys() throws -> [SharedKey] {
        try ready()
        return try FileManager.default.contentsOfDirectory(atPath: directory.path).compactMap { name -> SharedKey? in
            guard name.hasSuffix(".age") else { return nil }
            let recipient = String(name.dropLast(4))
            var info = stat()
            guard SharedKey.isRecipient(recipient),
                  lstat(directory.appendingPathComponent(name).path, &info) == 0, info.st_mode & S_IFMT == S_IFREG
            else { return nil }
            return SharedKey(recipient: recipient)
        }.sorted { $0.recipient < $1.recipient }
    }

    /// 新しい鍵の組を作り、パスフレーズで暗号化して置く。戻り値の2つ目は、ディスクとの同期に成功したかどうか。
    func create(passphrase: Data, now: Date = Date()) throws -> (SharedKey, synced: Bool) {
        let pair = try VaultCodec.transform(6, Data())
        guard let newline = pair.firstIndex(of: 0x0A) else { throw SharedKeyError.format }
        let key = SharedKey(recipient: String(decoding: pair[(newline + 1)...], as: UTF8.self))
        return (key, try store(identity: pair[..<newline], key: key, passphrase: passphrase, now: now))
    }

    /// 鍵のファイル（Kagitaba の控えか、age-keygen の出力をパスフレーズで暗号化したもの）を復号し、このフォルダに置く。
    /// 同じ公開鍵の鍵がすでにあり、同じパスフレーズで開けて中身も同じなら、置き直さない（added が偽）。
    func importFile(_ encrypted: Data, passphrase: Data, now: Date = Date()) throws -> (SharedKey, added: Bool, synced: Bool) {
        let text = try VaultCodec.transform(1, encrypted, passphrase)
        let key = try Self.key(of: text)
        if try keys().contains(key) {
            guard (try? identity(of: key, passphrase: passphrase)) != nil else { throw SharedKeyError.existing }
            return (key, false, true)
        }
        // 注釈の行やほかの行を持ち込まないよう、秘密鍵の行だけを取り出して書き直す。
        guard let line = text.split(separator: 0x0A).first(where: { $0.starts(with: Data("AGE-SECRET-KEY-1".utf8)) }) else {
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
        return try VaultFile.write(try VaultCodec.transform(2, text, passphrase), to: fileURL(for: key), expected: nil).synced
    }
}
