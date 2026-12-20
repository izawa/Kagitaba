import Foundation
import CryptoKit
import Security

/// 共有用の保管庫（スキーマ 3）の失敗。docs/sharing.md の「信頼」の表の動作に対応する。
enum SharedVaultError: LocalizedError, Equatable {
    case format, signature, notMember, noKey, record, typedOnly
    case rollback(file: Int, recorded: Int)
    case conflict(generation: Int)
    case otherHistory(generation: Int)
    var errorDescription: String? {
        switch self {
        case .format: return "共有保管庫の形式が正しくありません。ファイルが壊れているか、Kagitaba 以外で書き換えられています。"
        case .signature: return "共有保管庫の署名を確かめられません。編集者以外が書き換えたおそれがあるので、開きません。"
        case .typedOnly: return "共有保管庫は Touch ID では開けません。自分の鍵のパスフレーズを入力してください。"
        case .notMember: return "この共有保管庫の名簿に、あなたの鍵がありません。担当者に確かめてください。"
        case .noKey: return "この共有保管庫を開ける鍵がありません。「ファイル」→「共有保管庫」→「自分の鍵を管理…」で鍵を確かめ、パスフレーズを確かめてください。"
        case .record: return "この Mac に記録した、共有保管庫の世代を読めません。キーチェーンを確かめてください。"
        case .rollback(let file, let recorded):
            return "このファイルは第\(file)世代で、この Mac が前に開いた第\(recorded)世代より古いので開きません。古い控えや同期の途中のファイルの可能性があります。"
        case .conflict(let generation):
            return "このファイルの第\(generation)世代は、この Mac が前に開いた第\(generation)世代と中身が違います。2人の編集者が同じ世代から保存した可能性があるので、開きません。担当者に確かめてください。"
        case .otherHistory(let generation):
            return "このファイルは、この Mac が前に開いた第\(generation)世代の続きではありません。別の履歴の可能性があるので、開きません。担当者に確かめてください。"
        }
    }
}

/// 署名を認める編集者。key は P-256 の公開鍵（X9.63 形式、65バイト）の Base64。
struct SharedEditor: Codable, Equatable, Sendable {
    let id: String
    let key: String
}

/// 名簿の1人。recipient は X25519 の公開鍵（age1…）。
struct SharedMember: Codable, Equatable, Sendable {
    let id, name, email, role, recipient: String
    var isEditor: Bool { role == "editor" }
}

/// 検証を終えた世代。digest は世代のハッシュ D[i]（16進数の小文字）。
struct SharedRevision: Equatable, Sendable {
    let generation: Int
    let signer: String
    let editors: [SharedEditor]
    let digest: String
}

/// 検証を終えた共有用の保管庫。項目と添付は、いまの VaultDocument に渡す。
/// 行の並びと署名の対象は docs/sharing.md の「ファイル形式」「署名の対象」のとおり。
struct SharedVault {
    let vaultID: String
    /// 第1世代から順の、検証を終えた世代。
    let revisions: [SharedRevision]
    let members: [SharedMember]
    let document: VaultDocument
    var latest: SharedRevision { revisions[revisions.count - 1] }

    static let domain = Data("Kagitaba shared vault revision v1".utf8) + [0]

    /// age のヘッダーの最初の区間が X25519 なら、共有用の保管庫として開く。
    static func isShared(_ ciphertext: Data) -> Bool {
        ciphertext.starts(with: Data("age-encryption.org/v1\n-> X25519 ".utf8))
    }

    private struct Kind: Decodable { let kind: String }
    private struct Header: Decodable { let kind: String; let schema: Int; let vault_id: String }
    private struct Revision: Decodable {
        let kind: String
        let generation: Int
        let previous: String?
        let signer: String
        let editors: [SharedEditor]
        let body_sha256: String
    }
    private struct Signature: Decodable { let kind, value: String }
    private struct Roster: Decodable { let kind, nonce: String; let members: [SharedMember] }

    /// 復号した中身を検証する。検証が終わるまで、項目を VaultDocument に渡さない。
    init(_ plain: Data) throws {
        let decoder = JSONDecoder()
        func decode<T: Decodable>(_ type: T.Type, _ line: Data) throws -> T {
            guard let value = try? decoder.decode(type, from: line) else { throw SharedVaultError.format }
            return value
        }
        // 行はすべて LF で終える。空行、CR、末尾の LF のないデータは拒む。行は LF を含めたバイト列で持つ。
        guard plain.last == 0x0A, !plain.contains(0x0D) else { throw SharedVaultError.format }
        var lines: [Data] = []
        var start = plain.startIndex
        for index in plain.indices where plain[index] == 0x0A {
            guard index > start else { throw SharedVaultError.format }
            lines.append(plain[start...index])
            start = index + 1
        }
        guard lines.count >= 5 else { throw SharedVaultError.format }   // header、revision、signature、roster、summary

        let headerLine = lines[0]
        let header = try decode(Header.self, headerLine)
        guard header.kind == "header", header.schema == 3, header.vault_id.count == 32,
              header.vault_id.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x41...0x46).contains($0) }) else { throw SharedVaultError.format }

        // revision と signature の組を、世代の順に読んで検証する。
        var revisions: [SharedRevision] = []
        var index = 1
        var bodyHash = ""
        while index < lines.count, try decode(Kind.self, lines[index]).kind == "revision" {
            let revision = try decode(Revision.self, lines[index])
            guard index + 1 < lines.count else { throw SharedVaultError.format }
            let signature = try decode(Signature.self, lines[index + 1])
            guard signature.kind == "signature", let signatureBytes = Data(base64Encoded: signature.value) else { throw SharedVaultError.format }
            let generation = revisions.count + 1
            guard revision.generation == generation, revision.previous == revisions.last?.digest,
                  Self.validEditors(revision.editors), revision.editors.contains(where: { $0.id == revision.signer })
            else { throw SharedVaultError.format }
            // 第1世代は自分の editors で、第 i 世代は第 i-1 世代の editors で検証する。
            let trusted = revisions.last?.editors ?? revision.editors
            guard let signer = trusted.first(where: { $0.id == revision.signer }),
                  let raw = Data(base64Encoded: signer.key), let key = try? P256.Signing.PublicKey(x963Representation: raw),
                  let ecdsa = try? P256.Signing.ECDSASignature(rawRepresentation: signatureBytes)
            else { throw SharedVaultError.signature }
            let message = Self.domain + headerLine + lines[index]
            guard key.isValidSignature(ecdsa, for: message) else { throw SharedVaultError.signature }
            revisions.append(SharedRevision(generation: generation, signer: revision.signer, editors: revision.editors,
                                            digest: Self.hex(SHA256.hash(data: message))))
            bodyHash = revision.body_sha256
            index += 2
        }
        guard !revisions.isEmpty, index < lines.count - 1 else { throw SharedVaultError.format }

        // 中身（roster の行の先頭から summary の行の LF まで）は、最新の世代の body_sha256 で署名に含まれる。
        let body = plain[lines[index].startIndex...]
        guard bodyHash == Self.hex(SHA256.hash(data: body)) else { throw SharedVaultError.signature }
        let roster = try decode(Roster.self, lines[index])
        guard roster.kind == "roster", Data(base64Encoded: roster.nonce)?.count == 32, Self.validMembers(roster.members),
              Set(roster.members.filter(\.isEditor).map(\.id)) == Set(revisions[revisions.count - 1].editors.map(\.id))
        else { throw SharedVaultError.format }

        let items = lines[(index + 1)..<(lines.count - 1)]
        guard try decode(Kind.self, lines[lines.count - 1]).kind == "summary",
              items.allSatisfy(Self.addedInKagitaba)
        else { throw SharedVaultError.format }
        var inner = Data("{\"kind\":\"header\",\"schema\":2}\n".utf8)
        items.forEach { inner.append($0) }
        inner.append(Data("{\"kind\":\"summary\"}\n".utf8))
        do { document = try VaultDocument(inner) } catch { throw SharedVaultError.format }

        vaultID = header.vault_id
        self.revisions = revisions
        members = roster.members
    }

    /// 初めて開く Mac で、担当者の表示と照らし合わせる文字列。保管庫 ID、世代番号、最新の世代のハッシュをまとめる。
    var confirmation: String { Self.confirmation(vaultID: vaultID, generation: latest.generation, digest: latest.digest) }

    static func confirmation(vaultID: String, generation: Int, digest: String) -> String {
        let hex = Array(digest)
        let groups = stride(from: 0, to: hex.count, by: 8).map { String(hex[$0..<min($0 + 8, hex.count)]) }
        return "\(vaultID.prefix(8))-第\(generation)世代-" + groups.joined(separator: " ")
    }

    static func hex<D: Sequence>(_ bytes: D) -> String where D.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func validEditors(_ editors: [SharedEditor]) -> Bool {
        !editors.isEmpty && Set(editors.map(\.id)).count == editors.count && Set(editors.map(\.key)).count == editors.count
            && editors.allSatisfy { !$0.id.isEmpty && Data(base64Encoded: $0.key).flatMap { try? P256.Signing.PublicKey(x963Representation: $0) } != nil }
    }

    private static func validMembers(_ members: [SharedMember]) -> Bool {
        !members.isEmpty && Set(members.map(\.id)).count == members.count && Set(members.map(\.recipient)).count == members.count
            && members.allSatisfy { !$0.id.isEmpty && ["editor", "viewer"].contains($0.role) && SharedKey.isRecipient($0.recipient) }
    }

    /// 共有用の保管庫に置ける項目と添付は、Kagitaba で追加した形（docs/format.md）に限る。1Password から移した来歴は持ち込ませない。
    private static func addedInKagitaba(_ line: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let kind = object["kind"] as? String, ["item", "attachment"].contains(kind) else { return false }
        return object["path"] == nil && object["source_base64"] == nil && object["candidate_base64"] == nil
    }
}

/// 開いている共有用の保管庫の、GUI に出す情報。秘密を含まない。
struct SharedVaultInfo: Equatable, Sendable {
    let vaultID: String
    let generation: Int
    let members: [SharedMember]
    let editors: [SharedEditor]
    let confirmation: String

    init(_ vault: SharedVault) {
        vaultID = vault.vaultID
        generation = vault.latest.generation
        members = vault.members
        editors = vault.latest.editors
        confirmation = vault.confirmation
    }
}

/// この Mac が、共有用の保管庫ごとに最後に受け入れた世代。ログインキーチェーンに置き、同期しない。
struct SharedTrustRecord: Codable, Equatable, Sendable {
    var generation: Int
    var digest: String
    var editors: [SharedEditor]
}

/// 開いたファイルを、この Mac の記録と照らし合わせた結果。
enum SharedTrust: Equatable {
    /// 開いてよい。記録を進めるときは、新しい記録を持つ。
    case accept(update: SharedTrustRecord?)
    /// 記録がない。担当者の表示と照らし合わせてから開く。
    case firstOpen
}

extension SharedVault {
    /// docs/sharing.md の「信頼」の表のとおりに判定する。開けないときは投げる。
    func evaluate(_ record: SharedTrustRecord?) throws -> SharedTrust {
        let current = SharedTrustRecord(generation: latest.generation, digest: latest.digest, editors: latest.editors)
        guard let record else { return .firstOpen }
        let m = latest.generation, n = record.generation
        if m < n { throw SharedVaultError.rollback(file: m, recorded: n) }
        if m == n {
            guard latest.digest == record.digest else { throw SharedVaultError.conflict(generation: n) }
            return .accept(update: nil)
        }
        guard n >= 1, revisions[n - 1].digest == record.digest else { throw SharedVaultError.otherHistory(generation: n) }
        return .accept(update: current)
    }

    var trustRecord: SharedTrustRecord {
        SharedTrustRecord(generation: latest.generation, digest: latest.digest, editors: latest.editors)
    }
}

/// 各 Mac の記録の置き場所。試験では差し替える。
struct SharedTrustStore: Sendable {
    /// 記録がなければ nil。読めなければ投げる（初めて開くときと同じに扱わない）。
    let load: @Sendable (String) throws -> SharedTrustRecord?
    let save: @Sendable (String, SharedTrustRecord) throws -> Void

    /// メモリにだけ置く。試験の既定に使い、利用者のキーチェーンに触れない。
    static func memory() -> SharedTrustStore {
        final class Box: @unchecked Sendable { var records: [String: SharedTrustRecord] = [:]; let lock = NSLock() }
        let box = Box()
        return SharedTrustStore(load: { id in box.lock.withLock { box.records[id] } },
                                save: { id, record in box.lock.withLock { box.records[id] = record } })
    }

    static let keychain = SharedTrustStore(
        load: { id in
            var q = query(id)
            q[kSecReturnData as String] = true
            var out: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &out)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess, let data = out as? Data,
                  let record = try? JSONDecoder().decode(SharedTrustRecord.self, from: data) else { throw SharedVaultError.record }
            return record
        },
        save: { id, record in
            // 前の記録を消してから足すと、その間に終了したときに記録が失われ、巻き戻しを検出できなくなる。前の記録は書き換える。
            let data = try JSONEncoder().encode(record)
            let status = SecItemUpdate(query(id) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            if status == errSecSuccess { return }
            guard status == errSecItemNotFound else { throw SharedVaultError.record }
            var q = query(id)
            q[kSecValueData as String] = data
            q[kSecAttrLabel as String] = "Kagitaba 共有保管庫の世代（\(id.prefix(8))）"
            guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw SharedVaultError.record }
        })

    private static func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "org.izawa.Kagitaba.shared-vault", kSecAttrAccount as String: id]
    }
}
