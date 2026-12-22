import Foundation
import CryptoKit
import Security

/// 共有用の保管庫（スキーマ 3）の失敗。docs/sharing.md の「信頼」の表の動作に対応する。
enum SharedVaultError: LocalizedError, Equatable {
    case invalidBackup, personalOnly, sameVault
    case format, signature, notMember, noKey, record, typedOnly, recordChanged, staleRecord, staleRoster, rosterBusy, readBack, noSigner, soleEditor, backup
    case mixedKinds, tooManyMembers, backupKey, wrongKeyPassphrase, unlistedKey, switchRoster
    case noKeyOfKind(SharedKeyKind)
    case rosterChanged, noEditors, memberID, signerChanged, duplicateRecipient, duplicateSigningKey
    case rollback(file: Int, recorded: Int)
    case conflict(generation: Int)
    case otherHistory(generation: Int)
    var errorDescription: String? {
        switch self {
        case .rosterChanged: return "名簿を編集したときと世代か署名者が違います。保管庫を開き直して、名簿を確かめてください。"
        case .noEditors: return "名簿には編集者を1人以上残してください。"
        case .memberID: return "名簿に ID のないメンバーか、同じ ID のメンバーがいます。"
        case .signerChanged: return "自分を編集者から外したり、自分の復号用の公開鍵を変更したりすることはできません。"
        case .duplicateRecipient: return "同じ復号用の公開鍵を複数のメンバーに登録できません。"
        case .duplicateSigningKey: return "同じ署名用の公開鍵を複数の編集者に登録できません。"
        case .mixedKinds: return "X25519 の鍵と量子耐性の鍵は、1つの保管庫で一緒に使えません。全員の復号用の公開鍵を同じ種類にそろえてください。"
        case .tooManyMembers: return "メンバー全員の公開鍵を合わせた大きさが、1つの保管庫で扱える上限（64 KiB）を超えます。量子耐性の鍵では33人、X25519 の鍵では1,024人までです。"
        case .backupKey: return "このバックアップを開けません。保存したときに使っていた鍵を選び、その鍵のパスフレーズを入力してください。"
        case .unlistedKey:
            return "量子耐性の鍵のファイルはありますが、公開鍵のファイル（.pub）が欠けているか壊れているため、使えません。"
                + "「ファイル」→「共有保管庫」→「自分の鍵を管理…」→「鍵のファイルを読み込む…」で、鍵のファイルか控えを読み込み直してください。"
        case .switchRoster: return "量子耐性の鍵への切り替えと一緒に、メンバーの追加、削除、役割の変更はできません。別々に保存してください。"
        case .wrongKeyPassphrase: return "鍵を確認できませんでした。選んだ鍵のパスフレーズを確かめてください。"
        case .noKeyOfKind(let kind):
            return "この共有保管庫を開くには、\(kind.keyName)が必要ですが、この Mac にはありません。"
                + "「ファイル」→「共有保管庫」→「自分の鍵を管理…」で、\(kind.keyName)を作るか、控えを読み込んでください。作った鍵は、担当者に名簿へ入れてもらってください。"
        case .personalOnly: return "共有用の保管庫からは取り込めません。個人用の保管庫を選んでください。"
        case .sameVault: return "開いている共有保管庫そのものは取り込めません。個人用の保管庫を選んでください。"
        case .invalidBackup: return "このバックアップは、開いている共有保管庫の履歴に含まれる過去の世代ではありません。"
        case .format: return "共有保管庫の形式が正しくありません。ファイルが壊れているか、Kagitaba 以外で書き換えられています。"
        case .signature: return "共有保管庫の署名を確かめられません。編集者以外が書き換えたおそれがあるので、開きません。"
        case .typedOnly: return "この Touch ID の登録では、この保管庫を開けません。パスフレーズを入力してください。"
        case .noSigner: return "この鍵には、この Mac の署名用の鍵がありません。「自分の鍵を管理…」で署名用の鍵を作ってください。"
        case .backup: return "この Mac のバックアップのフォルダを使えないため、保存できません。フォルダのアクセス権を確かめてください。未保存の編集は「ファイル」→「共有保管庫」→「作業控えを書き出す…」で残せます。"
        case .soleEditor: return "編集者はあなた1人です。この Mac の署名用の鍵を失うと、共有保管庫を作り直すことになります。"
        case .recordChanged: return "確かめているあいだに、この Mac の記録が変わりました。保管庫を開き直してください。"
        case .staleRecord:
            return "この Mac は、編集を始めたあとに、この共有保管庫の新しい世代を受け入れています。上書きしないよう保存を止めました。"
                + "「ファイル」→「共有保管庫」→「作業控えを書き出す…」で編集を残してから、開き直して変更を入れ直してください。"
        case .staleRoster:
            return "名簿を変更しているあいだに、共有保管庫が更新されたので、保存を止めました。名簿の変更は保存されていません。"
                + "保管庫を開き直し、最新の名簿を確かめてから、変更を入れ直してください。"
        case .rosterBusy:
            return "保存先のフォルダがロックされていたので、名簿の変更を保存できませんでした。ほかの Kagitaba が保存している可能性があります。"
                + "少し待ってから、「メンバーを変更…」で変更を入れ直してください。"
        case .readBack:
            return "共有保管庫を書き込みましたが、読み戻した中身を確かめられませんでした。この Mac の記録は進めていません。開き直して中身を確かめてください。"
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

extension SharedVaultError {
    /// 世代番号を除いた種類。記録と食い違う種類かを比べるために使う。
    enum Kind { case rollback, conflict, otherHistory, other }
    var kind: Kind {
        switch self {
        case .rollback: return .rollback
        case .conflict: return .conflict
        case .otherHistory: return .otherHistory
        default: return .other
        }
    }
}

/// 署名を認める編集者。key は P-256 の公開鍵（X9.63 形式、65バイト）の Base64。
struct SharedEditor: Codable, Equatable, Sendable {
    let id: String
    let key: String
}

/// 名簿の1人。recipient は復号用の公開鍵（age1… か age1pq1…）。
struct SharedMember: Codable, Equatable, Sendable {
    let id, name, email, role, recipient: String
    var isEditor: Bool { role == "editor" }
}

/// 検証を終えた世代。digest は世代のハッシュ D[i]（16進数の小文字）。
/// signerKey は、署名の検証に使った公開鍵（Base64）。自分の署名かどうかは、ID でなくこの鍵で比べる。
struct SharedRevision: Equatable, Sendable {
    let generation: Int
    let signer: String
    let signerKey: String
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
    /// header の行と、第1世代から最新までの revision と signature の行。どれも LF を含む元のバイト列で、次の世代を足すときにそのまま使う。
    let headerLine: Data
    let signedLines: Data
    var latest: SharedRevision { revisions[revisions.count - 1] }

    static let domain = Data("Kagitaba shared vault revision v1".utf8) + [0]

    /// 種類を見分けるのに読む、ファイルの先頭の長さ。
    static let headLength = 64

    /// age のヘッダーの最初の区間から、宛先の鍵の種類を見分ける。共有用の保管庫でなければ nil。
    static func kind(of ciphertext: Data) -> SharedKeyKind? {
        SharedKeyKind.allCases.first { ciphertext.starts(with: Data("age-encryption.org/v1\n-> \($0.stanza) ".utf8)) }
    }

    static func isShared(_ ciphertext: Data) -> Bool { kind(of: ciphertext) != nil }

    /// 名簿の全員に宛てて暗号化するときに、Bridge に渡す公開鍵の一覧。
    static func recipientList(_ members: [SharedMember]) -> Data { Data(members.map(\.recipient).joined(separator: "\n").utf8) }

    /// 名簿の全員が使う鍵の種類。読み込むときに、全員が同じ種類であることを確かめてある。
    var keyKind: SharedKeyKind { SharedKey(recipient: members[0].recipient).kind }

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
            revisions.append(SharedRevision(generation: generation, signer: revision.signer, signerKey: signer.key, editors: revision.editors,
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
        self.headerLine = Data(headerLine)
        self.signedLines = Data(plain[lines[1].startIndex..<lines[index].startIndex])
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
            && editors.allSatisfy { !$0.id.isEmpty && SharedMemberInvitation.isSingleLine($0.id) && Data(base64Encoded: $0.key).flatMap { try? P256.Signing.PublicKey(x963Representation: $0) } != nil }
    }

    private static func validMembers(_ members: [SharedMember]) -> Bool {
        !members.isEmpty && Set(members.map(\.id)).count == members.count && Set(members.map(\.recipient)).count == members.count
            && Set(members.map { SharedKey.kind(of: $0.recipient) }).count == 1
            && members.allSatisfy { !$0.id.isEmpty && SharedMemberInvitation.isSingleLine($0.id) && ["editor", "viewer"].contains($0.role)
                && SharedKey.isRecipient($0.recipient) && (try? SharedMemberInvitation.validateContact(name: $0.name, email: $0.email)) != nil }
    }

    /// 共有用の保管庫に置ける項目と添付は、Kagitaba で追加した形（docs/format.md）に限る。1Password から移した来歴は持ち込ませない。
    static func addedInKagitaba(_ line: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let kind = object["kind"] as? String, ["item", "attachment"].contains(kind) else { return false }
        return object["path"] == nil && object["source_base64"] == nil && object["candidate_base64"] == nil
    }
}

extension SharedVault {
    /// 次の世代のファイル（暗号化する前の中身）を組み立てる。roster を省くと名簿と編集者を引き継ぐ。
    /// content は項目と添付の行（VaultDocument.sharedContent）。sign はメッセージに署名し、r‖s の 64 バイトを返す。
    func appending(content: Data, roster: ValidatedRoster? = nil, signer id: String, sign: (Data) throws -> Data) throws -> Data {
        if let roster, !roster.matches(self, signer: id) { throw SharedVaultError.rosterChanged }
        guard latest.editors.contains(where: { $0.id == id }) else { throw SharedVaultError.noSigner }
        return try Self.assemble(header: headerLine, signed: signedLines, generation: latest.generation + 1, previous: latest.digest,
                                 signer: id, editors: roster?.editors ?? latest.editors, members: roster?.members ?? members,
                                 content: content, sign: sign)
    }

    /// 編集者1人だけの、空の第1世代を組み立てる。editorKey は署名用の公開鍵（X9.63 形式）。
    static func create(member: SharedMember, editorKey: Data, sign: (Data) throws -> Data) throws -> Data {
        var id = Data(count: 16)
        guard id.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }) == errSecSuccess else {
            throw SharedVaultError.format
        }
        let header = Data("{\"kind\":\"header\",\"schema\":3,\"vault_id\":\"\(hex(id).uppercased())\"}\n".utf8)
        return try assemble(header: header, signed: Data(), generation: 1, previous: nil, signer: member.id,
                            editors: [SharedEditor(id: member.id, key: editorKey.base64EncodedString())], members: [member],
                            content: Data(), sign: sign)
    }

    private static func assemble(header: Data, signed: Data, generation: Int, previous: String?, signer: String,
                                 editors: [SharedEditor], members: [SharedMember], content: Data,
                                 sign: (Data) throws -> Data) throws -> Data {
        struct Roster: Encodable { let kind = "roster", nonce: String, members: [SharedMember] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        func json(_ value: some Encodable) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }
        // nonce は保存のたびに作る。あとから加わったメンバーが、過去の body_sha256 から以前の中身を推し量れないようにする。
        let nonce = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64EncodedString()
        let body = Data((try json(Roster(nonce: nonce, members: members)) + "\n").utf8) + content + Data("{\"kind\":\"summary\"}\n".utf8)
        // previous は第1世代でも省かず null を書く。
        let revision = Data(("{\"kind\":\"revision\",\"generation\":\(generation),\"previous\":" + (try previous.map(json) ?? "null")
            + ",\"signer\":" + (try json(signer)) + ",\"editors\":" + (try json(editors))
            + ",\"body_sha256\":\"\(hex(SHA256.hash(data: body)))\"}\n").utf8)
        let signature = try sign(domain + header + revision)
        let signatureLine = Data("{\"kind\":\"signature\",\"value\":\"\(signature.base64EncodedString())\"}\n".utf8)
        return header + signed + revision + signatureLine + body
    }
}

/// 開いている共有用の保管庫の、GUI に出す情報。秘密を含まない。
struct SharedVaultInfo: Equatable, Sendable {
    let vaultID: String
    let generation: Int
    let members: [SharedMember]
    let editors: [SharedEditor]
    let confirmation: String
    /// 編集者として開いたか。
    let editable: Bool

    init(_ vault: SharedVault, editable: Bool = false) {
        self.editable = editable
        vaultID = vault.vaultID
        generation = vault.latest.generation
        members = vault.members
        editors = vault.latest.editors
        confirmation = vault.confirmation
    }
}

/// この Mac が、共有用の保管庫ごとに最後に受け入れた世代。ログインキーチェーンに置き、同期しない。
/// 競合のあとで記録を開いた履歴に合わせるために、次の3つも持つ（docs/sharing.md の「保存と競合」）。
/// - localKey: 記録したとき、この Mac で使えた署名用の公開鍵（Base64）。なければ nil。
/// - firstDigest: 第1世代のハッシュ。同じ保管庫 ID の無関係な履歴に合わせないために比べる。
/// - lastOther: localKey 以外が署名した最後の世代。合わせると捨てる世代が、すべて自分の署名だと確かめるために比べる。
/// - alignBase: 照らし合わせずに記録を合わせるときに、開いたファイルに残っていなければならない世代。この Mac が受け入れた世代と、
///   この Mac で権限を取り消して保存した世代が入る。取り消しのない自分の保存では進めない。nil の記録（古いバージョンの記録）には合わせない。
/// - signerName: 記録した世代の署名者の名前。競合のときに、まだ信頼していないファイルの名簿ではなく、この Mac の記録から表示する。
struct SharedTrustRecord: Codable, Equatable, Sendable {
    var generation: Int
    var digest: String
    var editors: [SharedEditor]
    var localKey: String? = nil
    var firstDigest: String? = nil
    var lastOther: Point? = nil
    /// 記録した世代に署名したメンバーの ID。競合のときに、記録とファイルのどちらを残すかを判断する材料として GUI に出す。
    var signer: String? = nil
    var alignBase: Point? = nil
    var signerName: String? = nil

    struct Point: Codable, Equatable, Sendable {
        let generation: Int
        let digest: String
    }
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
    /// localKey は、この Mac で使える署名用の公開鍵（Base64）。記録を進めるときに一緒に記録する。
    func evaluate(_ record: SharedTrustRecord?, localKey: String? = nil) throws -> SharedTrust {
        guard let record else { return .firstOpen }
        let m = latest.generation, n = record.generation
        if m < n { throw SharedVaultError.rollback(file: m, recorded: n) }
        if m == n {
            guard latest.digest == record.digest else { throw SharedVaultError.conflict(generation: n) }
            // 世代は同じでも、署名用の鍵を作ったあとなどで、記録の補足が変わることがある。合わせるときに残す世代は引き継ぐ。
            let current = trustRecord(localKey: localKey, alignBase: record.alignBase)
            return .accept(update: record == current ? nil : current)
        }
        guard n >= 1, revisions[n - 1].digest == record.digest else { throw SharedVaultError.otherHistory(generation: n) }
        // 受け入れた世代は、取り消しを含むかを確かめられないので、合わせるときに残す世代にする。
        return .accept(update: trustRecord(localKey: localKey))
    }

    var latestPoint: SharedTrustRecord.Point { .init(generation: latest.generation, digest: latest.digest) }

    /// この Mac の記録。alignBase を省くと、最新の世代を合わせるときに残す世代にする（受け入れた、または照らし合わせた世代）。
    func trustRecord(localKey: String? = nil, alignBase: SharedTrustRecord.Point? = nil) -> SharedTrustRecord {
        let other = revisions.last { $0.signerKey != localKey }
        return SharedTrustRecord(generation: latest.generation, digest: latest.digest, editors: latest.editors, localKey: localKey,
                                 firstDigest: revisions[0].digest, lastOther: other.map { .init(generation: $0.generation, digest: $0.digest) },
                                 signer: latest.signer, alignBase: alignBase ?? latestPoint,
                                 signerName: members.first { $0.id == latest.signer }?.name)
    }

    /// 保存した世代の記録。権限を取り消した保存では、その世代を合わせるときに残す世代にする。
    /// 取り消しのない保存では、保存の前の記録の値を引き継ぐ（古い記録で値がなければ、保存の前の世代にする）。
    func savedTrustRecord(localKey: String?, previous: SharedTrustRecord?, from original: SharedVault) -> SharedTrustRecord {
        let revoked = !SharedRoster(self).revocation(from: SharedRoster(original)).isEmpty
        return trustRecord(localKey: localKey, alignBase: revoked ? latestPoint : previous?.alignBase ?? original.latestPoint)
    }

    /// 競合や巻き戻しで開けなかったファイルに、この Mac の記録を合わせてよいか（docs/sharing.md の「保存と競合」）。
    /// 合わせてよいのは、記録したときと同じ署名用の鍵を持つ編集者が、自分の署名した世代だけを捨てるときに限る。
    /// 捨てる世代に、この Mac で権限を取り消した世代や、この Mac が受け入れた世代があれば合わせない（alignBase が残っていることで確かめる）。
    func canAlign(_ record: SharedTrustRecord, localKey: String) -> Bool {
        func contains(_ point: SharedTrustRecord.Point) -> Bool {
            point.generation >= 1 && point.generation <= record.generation && point.generation <= revisions.count
                && revisions[point.generation - 1].digest == point.digest
        }
        guard record.localKey == localKey, record.firstDigest == revisions[0].digest,
              latest.editors.contains(where: { $0.key == localKey }), let base = record.alignBase, contains(base) else { return false }
        guard let other = record.lastOther else { return true }
        return contains(other)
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
