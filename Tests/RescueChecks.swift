import Foundation

extension RoundTrip {
    // 救出時の削除状態と問題の記録、スキーマ 1 の付随ファイルの扱いを確かめる。
    static func checkRescueRecords() throws {
        func line(_ value: [String: Any]) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
        }
        // title が文字列でなくても、種別は墓標として読む。
        let tombstone = Data(#"{"typeName":"system.Tombstone","title":1}"#.utf8).base64EncodedString()
        let rows = try [
            line(["kind": "header", "schema": 2]),
            line(["kind": "item", "id": "A", "status": "recovered", "details": [:], "index_deleted": false, "item_deleted": true,
                  "issues": ["deletion_conflict"]]),
            line(["kind": "item", "id": "B", "status": "recovered", "details": [:], "issues": ["item_deletion_unknown"]]),
            line(["kind": "item", "id": "C", "status": "recovered", "details": [:], "deleted": false,
                  "issues": ["item_duplicate", "filename_mismatch", "future_code"]]),
            line(["kind": "item", "id": "D", "status": "recovered", "details": [:]]),
            line(["kind": "item", "id": "E", "status": "recovered", "source_base64": tombstone, "index_deleted": false, "item_deleted": true,
                  "issues": ["deletion_conflict"]]),
            line(["kind": "summary", "summary": [:]])
        ]
        var doc = try VaultDocument(Data((rows.joined(separator: "\n") + "\n").utf8))
        let shelves = doc.entries.map(\.shelf)
        require(shelves == [.undetermined, .undetermined, .items, .items, .undetermined], "削除状態の振り分け")
        let (a, b, c, e) = (doc.entries[0], doc.entries[1], doc.entries[2], doc.entries[4])
        require(a.deletionSources == "索引では未削除、項目では削除済み" && b.deletionSources == "索引では不明、項目では不明", "削除フラグの説明")
        require(c.issues == ["item_duplicate", "filename_mismatch", "future_code"] && Entry.issueDescription("future_code") == "future_code", "救出時の問題")
        require(!e.editable, "未確定の墓標は読み取り専用")
        do { try doc.change(e.id, .init(deleted: true)); fatalError("墓標の削除状態を変更") } catch VaultError.format {}

        try doc.change(a.id, .init(title: "題名だけ変更"))
        require(doc.entries[0].shelf == .undetermined, "題名の編集では未確定のまま")
        try doc.change(a.id, .init(deleted: true))
        try doc.change(b.id, .init(deleted: false))
        let reopened = try VaultDocument(doc.serialized())
        require(reopened.entries.map(\.shelf) == [.trash, .items, .items, .items, .undetermined], "決めた削除状態の保存")
        require(reopened.entries[0].issues == ["deletion_conflict"], "救出時の記録の保持")
    }
}

extension RoundTrip {
    // スキーマ 1 を書き出した当時の AgileDump（コミット d3fc81a）は、添付ディレクトリの .def と .icn も
    // attachment として保存した。名前に拡張子があるため識別子とみなさず、親候補を出力しない。
    static func checkSchema1Sidecars() throws {
        func line(_ value: [String: Any]) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
        }
        let parent = String(repeating: "0", count: 31) + "4", body = String(repeating: "0", count: 31) + "7"
        let dir = "a/default/files/\(parent)/"
        let sidecar: [String: Any] = ["kind": "attachment", "status": "preserved", "issues": ["attachment_path_unknown", "attachment_needs_verification"]]
        let rows = try [
            line(["kind": "header", "schema": 1]),
            line(["kind": "item", "id": parent, "status": "recovered", "details": [:]]),
            line(["kind": "attachment", "path": dir + body, "id": body, "parent_candidate": parent, "status": "candidate",
                  "candidate_base64": Data("本体".utf8).base64EncodedString(), "issues": ["attachment_needs_verification"]]),
            line(sidecar.merging(["path": dir + body + ".def"]) { $1 }),
            line(sidecar.merging(["path": dir + body + ".icn"]) { $1 }),
            line(["kind": "summary", "summary": [:]])
        ]
        let doc = try VaultDocument(Data((rows.joined(separator: "\n") + "\n").utf8))
        let linked = doc.linkedAttachments[doc.entries[0].id] ?? []
        require(doc.attachments == 3 && linked.count == 1 && linked[0].name == body && linked[0].hasCandidate, "スキーマ 1 では添付本体だけを関連付ける")
    }
}
