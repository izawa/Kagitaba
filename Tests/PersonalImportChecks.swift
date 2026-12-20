import Foundation

extension RoundTrip {
    static func checkPersonalImport(from archive: VaultDocument, original: Entry, candidate: VaultAttachment) throws {
        let target = try VaultDocument.empty()
        let mode = ImportMode.personal(at: 123)
        let invalid = ImportSelection(itemRow: original.id, attachmentRows: [candidate.id])
        require((try? target.importing(from: archive, selections: [invalid], mode: mode)) == nil,
                "1Password から移した添付を拒む。")

        var source = archive
        let row = try source.add(.login, at: Date(timeIntervalSince1970: 12))
        let uuid = source.entries.last!.uuid
        let details = #"{"future":[123456789012345678901,0.12345678901234567890],"nested":{"unknown":true}}"#
        let url = "https://example.org/signin"
        let origins = ["https://other.example.org"]
        try source.change(row, .init(title: "追加した項目", website: url, details: details, loginOrigins: origins))
        let empty = try PendingAttachment(name: "空", data: Data(), parent: uuid)
        let skipped = try PendingAttachment(name: "選ばない", data: Data([1]), parent: uuid)
        _ = try source.changeAttachments(for: row, adding: [empty, skipped], removing: [])
        try source.change(row, .init(deleted: true))
        let selections = [ImportSelection(itemRow: original.id, attachmentRows: []),
                          ImportSelection(itemRow: row, attachmentRows: [source.linkedAttachments[row]![0].id])]
        let result = try target.importing(from: source, selections: selections, mode: mode)
        let doc = result.document
        let lines = try doc.sharedContent().split(separator: 10)
        require(result.addedRows == [1, 2] && result.attachmentCount == 1 && lines.count == 3,
                "選んだ項目と添付だけを取り込む。")
        let basic: Set<String> = ["kind", "status", "id", "vault_title", "vault_category", "details", "vault_created_at", "vault_updated_at"]
        let file: Set<String> = ["kind", "id", "parent_candidate", "vault_filename", "vault_data_base64"]
        let rows = try lines.map { try JSONSerialization.jsonObject(with: $0) as! [String: Any] }
        require(Set(rows[0].keys) == basic && Set(rows[1].keys) == basic.union(["vault_url", "vault_url_confirmed", "vault_login_origins"])
                && Set(rows[2].keys) == file, "来歴や削除の状態を含めず、共有を許したキーだけで行を作る。")
        let ids = Set(rows.compactMap { $0["id"] as? String })
        require(ids.count == 3 && ids.isDisjoint(with: [original.uuid, uuid, empty.id]) &&
                rows[2]["parent_candidate"] as? String == doc.entries[1].uuid, "新しい識別子を割り当て、添付を新しい親に結び付ける。")
        require(doc.entries.allSatisfy { $0.shelf == .items && $0.createdAt == 123 && $0.updatedAt == 123 && !$0.rescued },
                "ゴミ箱から出し、作成日時と更新日時に取り込み時刻を使う。")
        require(try doc.details(1).contains("9007199254740993") && doc.entries[0].title == original.title &&
                doc.entries[0].category == original.category, "移行元のタイトル、種類、詳細を保つ。")
        let copy = doc.entries[1]
        require(copy.title == "追加した項目" && copy.website == url && copy.websiteConfirmed && copy.loginOrigins == origins &&
                String(decoding: lines[1], as: UTF8.self).contains(details), "ウェブサイトとログイン先、未知のキー、数値の精度を保つ。")
        require(try VaultCodec.transform(4, Data(lines[2])).isEmpty && doc.linkedAttachments[2]?.first?.name == "空",
                "0 バイトの添付を取り込む。")
        try checkPersonalWebsite()
        try checkBlockedPersonalItems()
        try checkPersonalAttachmentLimit()
    }

    private static func personalDocument(_ rows: [String]) throws -> VaultDocument {
        let lines = [#"{"kind":"header","schema":2}"#] + rows + [#"{"kind":"summary"}"#]
        return try VaultDocument(Data(lines.joined(separator: "\n").utf8))
    }

    private static func checkPersonalWebsite() throws {
        let url = "https://example.org"
        let origin = LoginOrigin(request: url)!
        let source = Data(#"{"typeName":"webforms.WebForm","location":"https://example.org"}"#.utf8).base64EncodedString()
        let fields = #"[{"name":"username","value":"u"},{"name":"password","value":"p"}]"#
        let row = #"{"kind":"item","status":"recovered","source_base64":"\#(source)","vault_url":"\#(url)","details":{"fields":\#(fields)}}"#
        var doc = try personalDocument([row])
        let selection = ImportSelection(itemRow: 1, attachmentRows: [])
        func imported() throws -> VaultDocument {
            try VaultDocument.empty().importing(from: doc, selections: [selection], mode: .personal(at: 123)).document
        }
        require(doc.unverifiedMatches(for: origin).count == 1, "移行元の location と同じ値には確認の印が必要になる。")
        let unverified = try imported()
        require(unverified.entries[0].website.isEmpty && !unverified.entries[0].websiteWritten &&
                !unverified.entries[0].websiteConfirmed && unverified.loginCandidates(for: origin).isEmpty,
                "確認していないウェブサイトを写さず、Chrome の候補にも含めない。")
        try doc.change(1, .init(website: url))
        require(try imported().loginCandidates(for: origin).count == 1, "同じ値でも利用者が確認したあとは候補になる。")
    }

    private static func checkBlockedPersonalItems() throws {
        let tombstone = Data(#"{"typeName":"system.Tombstone"}"#.utf8).base64EncodedString()
        let doc = try personalDocument([
            #"{"kind":"item","status":"recovered","details":{}}"#,
            #"{"kind":"item","status":"recovered","source_base64":"\#(tombstone)","details":{}}"#,
            #"{"kind":"item","status":"failed","details":{}}"#,
            #"{"kind":"item","status":"recovered","issues":["deletion_conflict"],"details":{}}"#,
            #"{"kind":"item","status":"recovered","vault_login_origins":null,"details":{}}"#,
            #"{"kind":"item","status":"recovered","vault_login_origins":["https://example.org/private?token=abc"],"details":{}}"#,
            #"{"kind":"item","status":"recovered","vault_login_origins":["http://example.net"],"details":{}}"#,
            #"{"kind":"item","status":"recovered","vault_login_origins":["https://example.org","https://example.org"],"details":{}}"#
        ])
        let target = try VaultDocument.empty()
        for entry in doc.entries.dropFirst() {
            let selected = [1, entry.id].map { ImportSelection(itemRow: $0, attachmentRows: []) }
            require(entry.personalImportBlockReason?.isEmpty == false &&
                    (try? target.importing(from: doc, selections: selected, mode: .personal(at: 123))) == nil,
                    "選べない理由があり、選択に含まれていれば取り込み全体を拒む。")
        }
    }

    private static func checkPersonalAttachmentLimit() throws {
        func imported(_ bytes: Int) throws -> VaultDocument {
            let encoded = Data(repeating: 255, count: bytes).base64EncodedString()
            let source = try personalDocument([
                #"{"kind":"item","status":"recovered","id":"A","details":{}}"#,
                #"{"kind":"attachment","id":"B","parent_candidate":"A","vault_filename":"添付","vault_data_base64":"\#(encoded)","future":1,"path":"a/b","source_base64":"eA=="}"#,
                #"{"kind":"icon","id":"B","parent_candidate":"A","path":"a/b.icn"}"#
            ])
            let selected = ImportSelection(itemRow: 1, attachmentRows: [2])
            return try VaultDocument.empty().importing(from: source, selections: [selected], mode: .personal(at: 123)).document
        }
        let full = try imported(AttachmentFile.limit)
        let lines = try full.sharedContent().split(separator: 10)
        let attachment = try JSONSerialization.jsonObject(with: lines[1]) as! [String: Any]
        require(lines.count == 2 && attachment.count == 5 && attachment["vault_filename"] as? String == "添付",
                "添付から未知のキーと来歴を除き、アイコンを写さない。")
        require(try VaultCodec.transform(4, Data(lines[1])) == Data(repeating: 255, count: AttachmentFile.limit),
                "4 MiB の添付の内容を保つ。")
        do { _ = try imported(AttachmentFile.limit + 1); fatalError("4 MiB を1バイト超える添付を拒む。") }
        catch VaultError.attachmentLimit {}
    }
}
