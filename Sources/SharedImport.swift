import Foundation

extension SharedVault {
    /// 署名を検証したバックアップが、現在の履歴に含まれる過去の世代かを確かめる。
    func validateBackup(_ backup: SharedVault) throws {
        let m = backup.latest.generation
        guard backup.vaultID == vaultID, m >= 1, m < latest.generation,
              backup.latest.digest == revisions[m - 1].digest else { throw SharedVaultError.invalidBackup }
    }
}

extension Entry {
    /// 個人用から取り込めない理由を、項目を選ぶときと実際に取り込むときの両方で使う。
    var personalImportBlockReason: String? {
        if category == "system.Tombstone" { return "削除記録は取り込めません。" }
        if status != "recovered" { return "項目を復号できませんでした。" }
        if undetermined { return "削除の状態が決まっていません。" }
        if !editable { return "編集できない項目です。" }
        // 正規の形（https のオリジン）でない値や多すぎる値は、Chrome の照合では除かれるが、共有すると全員に渡るので、項目ごと拒む。
        if loginOriginsBroken || loginOrigins.count > VaultDocument.loginOriginLimit
            || Set(loginOrigins).count != loginOrigins.count
            || !loginOrigins.allSatisfy({ LoginOrigin(request: $0)?.text == $0 }) { return "ログイン先の形式が正しくありません。" }
        return nil
    }
}

private struct PersonalImportError: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

enum ImportMode: Sendable {
    case backup
    case personal(at: Int)   // 取り込み時刻（Unix 秒）

    var invalidSelection: Error {
        switch self {
        case .backup: return SharedVaultError.invalidBackup
        case .personal: return PersonalImportError(reason: "取り込む項目を選び直してください。")
        }
    }

    private func copy(_ line: Data, patch: [String: Any]) throws -> Data {
        guard SharedVault.addedInKagitaba(line) else { throw SharedVaultError.format }
        return try VaultCodec.transform(9, line, JSONSerialization.data(withJSONObject: patch))
    }

    func itemLine(_ line: Data, item: Entry, id: String) throws -> Data {
        switch self {
        case .backup:
            var patch: [String: Any] = ["id": id]
            if item.deleted { patch["deleted"] = false }
            return try copy(line, patch: patch)
        case .personal(let at):
            if let reason = item.personalImportBlockReason { throw PersonalImportError(reason: reason) }
            var request: [String: Any] = ["id": id, "vault_title": item.title, "vault_category": item.category,
                                          "vault_login_origins": item.loginOrigins, "at": at]
            // source_base64 を除くと移行元の location と比べられないので、取り込み元で判定する。
            if item.websiteVerified && !item.website.isEmpty {
                request["vault_url"] = item.website
                request["vault_url_confirmed"] = true
            }
            return try VaultCodec.transform(10, line, JSONSerialization.data(withJSONObject: request))
        }
    }

    func attachmentLine(_ line: Data, attachment: VaultAttachment, id: String, parent: String) throws -> Data {
        // 操作4は移行元の復号候補も読めるので、取り込める添付かを先に確かめる。
        guard attachment.source == .vault, let data = try? VaultCodec.transform(4, line) else { throw VaultError.attachmentData }
        guard data.count <= AttachmentFile.limit else { throw VaultError.attachmentLimit }
        switch self {
        case .backup:
            return try copy(line, patch: ["id": id, "parent_candidate": parent])
        case .personal:
            return try PendingAttachment(name: attachment.name, data: data, parent: parent, id: id).line
        }
    }
}

struct ImportSelection: Sendable {
    let itemRow: Int
    let attachmentRows: Set<Int>

    /// 親が一意に決まった添付のうち、Kagitaba で追加したものだけを元の行順で返す。
    func attachments(in source: VaultDocument) throws -> [VaultAttachment] {
        let selected = (source.linkedAttachments[itemRow] ?? []).filter { attachmentRows.contains($0.id) }
        guard selected.count == attachmentRows.count, selected.allSatisfy({ $0.source == .vault }) else {
            throw VaultError.attachmentData
        }
        return selected
    }
}

struct ImportResult {
    let document: VaultDocument
    let addedRows: [Int]
    let attachmentCount: Int
}

/// 取り込み元と取り込み先のどちらとも重ならない識別子を割り当てる。
struct ImportIDs {
    private var used: Set<String> = []

    mutating func reserve(_ lines: [Data]) throws {
        struct IDs: Decodable {
            let id, parent_candidate: String?
            enum CodingKeys: CodingKey { case id, parent_candidate }
            init(from decoder: Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                id = try? values.decode(String.self, forKey: .id)
                parent_candidate = try? values.decode(String.self, forKey: .parent_candidate)
            }
        }
        let decoder = JSONDecoder()
        for line in lines {
            let ids = try decoder.decode(IDs.self, from: line)
            if let id = ids.id { used.insert(id.uppercased()) }
            // 孤立した添付が新しい項目に結び付かないよう、親候補も除く。
            if let parent = ids.parent_candidate { used.insert(parent.uppercased()) }
        }
    }

    mutating func next() -> String {
        var id: String
        repeat { id = VaultDocument.makeID() } while !used.insert(id).inserted
        return id
    }
}
