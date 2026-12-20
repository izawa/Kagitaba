import Foundation

extension SharedVault {
    /// 署名を検証したバックアップが、現在の履歴に含まれる過去の世代かを確かめる。
    func validateBackup(_ backup: SharedVault) throws {
        let m = backup.latest.generation
        guard backup.vaultID == vaultID, m >= 1, m < latest.generation,
              backup.latest.digest == revisions[m - 1].digest else { throw SharedVaultError.invalidBackup }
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
