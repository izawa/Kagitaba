import Foundation
import CryptoKit

extension RoundTrip {
    static func checkSharedImport(in root: URL) throws {
        try checkRowPatch()
        try checkImportHistory()
        try checkImportAttachments()
        try checkImportBackups(in: root)
    }

    private static func checkRowPatch() throws {
        let line = Data(#"{"kind":"item","id":"old","details":{"id":"inner","x":123456789012345678901,"y":0.12345678901234567890},"unknown":[null,1e47]}"#.utf8)
        let patch = Data(#"{"id":"new","deleted":false}"#.utf8)
        let expected = #"{"deleted":false,"details":{"id":"inner","x":123456789012345678901,"y":0.12345678901234567890},"id":"new","kind":"item","unknown":[null,1e47]}"#
        require(try VaultCodec.transform(9, line, patch) == Data(expected.utf8), "指定したキーだけを置換、追加し、数値の精度を保つ。")
        for invalid in ["[]", "null", #"{"kind":"header"}"#, "{\"kind\":\n\"item\"}", #"{"kind":"item"}{}"#,
                        #"{"kind":"item","id":1,"id":2}"#] {
            require((try? VaultCodec.transform(9, Data(invalid.utf8), patch)) == nil, "変換できない行を拒む。")
        }
        for invalid in ["", "null", "[]", "{}{}", #"{"id":1,"id":2}"#] {
            require((try? VaultCodec.transform(9, line, Data(invalid.utf8))) == nil, "不正な置換内容を拒む。")
        }
    }

    private static func checkImportHistory() throws {
        let key = P256.Signing.PrivateKey()
        let sign = { (message: Data) in try key.signature(for: message).rawRepresentation }
        func recipient() throws -> String {
            let pair = try VaultCodec.transform(6, Data(), Data("x25519".utf8))
            return String(decoding: pair.split(separator: 10)[1], as: UTF8.self)
        }
        let editor = ("A", "editor", try recipient())
        let oldItem = #"{"kind":"item","id":"ABC","status":"recovered","deleted":true,"vault_title":"古い項目","vault_category":"webforms.WebForm","vault_url":"https://example.org","vault_url_confirmed":true,"vault_login_origins":["https://example.org"],"vault_created_at":12,"vault_updated_at":34,"details":{"future":[123456789012345678901,0.12345678901234567890]}}"#
        let file = #"{"kind":"attachment","id":"ABC","parent_candidate":"abc","vault_filename":"空","vault_data_base64":"","future":1e47}"#
        let item = #"{"kind":"item","id":"abc","status":"recovered","vault_title":"今の項目","details":{}}"#
        let firstBody = try SharedFixture.body(members: [editor, ("B", "viewer", recipient())], items: [oldItem, file])
        var fixture = SharedFixture()
        let editors = [SharedFixture.editor("A", key)]
        try fixture.append(signer: "A", key: key, editors: editors, body: firstBody)
        let first = try SharedVault(fixture.file(firstBody))
        let body = SharedFixture.body(members: [editor], items: [item, file])
        try fixture.append(signer: "A", key: key, editors: editors, body: body)
        let current = try SharedVault(fixture.file(body))
        let store = SharedTrustStore.memory()
        try store.save(current.vaultID, current.trustRecord())
        try current.validateBackup(first)
        let selected = [ImportSelection(itemRow: 1, attachmentRows: [2])]
        let result = try current.document.importing(from: first.document, selections: selected)
        require(result.addedRows == [3] && result.attachmentCount == 1, "項目と添付を末尾に追加する。")
        let copy = result.document.entries[1]
        require(copy.shelf == .items && copy.title == "古い項目" && copy.category == "webforms.WebForm" &&
                copy.website == "https://example.org" && copy.websiteConfirmed && copy.loginOrigins == [copy.website] &&
                copy.createdAt == 12 && copy.updatedAt == 34, "ゴミ箱から戻し、項目の値と日時を保つ。")
        let content = try result.document.sharedContent()
        require(try content.starts(with: current.document.sharedContent()), "既存の行をそのまま残す。")
        let text = String(decoding: content, as: UTF8.self)
        require(text.contains(#""future":[123456789012345678901,0.12345678901234567890]"#) &&
                text.components(separatedBy: #""future":1e47"#).count == 3, "項目と添付の未知の値を保つ。")
        require(try store.load(current.vaultID) == current.trustRecord() && current.document.entries.count == 1 &&
                first.document.entries[0].deleted, "取り込み候補を作っても記録や元の文書を変えない。")

        let next = try SharedVault(current.appending(content: content, signer: "A", sign: sign))
        require(next.members == current.members && next.members.map(\.id) == ["A"] && next.latest.generation == 3,
                "外した閲覧者を戻さず、今の名簿で次の世代を作る。")
        try next.validateBackup(first)
        try next.validateBackup(current)
        let again = try next.document.importing(from: first.document, selections: selected)
        require(try again.document.sharedContent().starts(with: content) && again.addedRows == [5], "再取り込みでも上書きしない。")
        struct Row: Decodable { let id: String; let parent_candidate: String? }
        let rows = try again.document.sharedContent().split(separator: 10).map { try JSONDecoder().decode(Row.self, from: $0) }
        let ids = Set(rows.dropFirst(2).map { $0.id.uppercased() })
        require(ids.count == 4 && !ids.contains("ABC") && rows[3].parent_candidate == rows[2].id &&
                rows[5].parent_candidate == rows[4].id, "項目と添付に別々の識別子を割り当て、それぞれ新しい親に結び付ける。")

        let other = try SharedVault(SharedVault.create(member: current.members[0], editorKey: key.publicKey.x963Representation, sign: sign))
        let branch = try SharedVault(first.appending(content: Data(), signer: "A", sign: sign))
        for invalid in [other, branch, next] {
            do { try next.validateBackup(invalid); fatalError("別の保管庫、別の履歴、同じ世代を拒む。") }
            catch SharedVaultError.invalidBackup {}
        }
        do { try current.validateBackup(next); fatalError("将来の世代を拒む。") } catch SharedVaultError.invalidBackup {}
        var broken = fixture
        broken.history[1] = Data("{\"kind\":\"signature\",\"value\":\"\(Data(count: 64).base64EncodedString())\"}\n".utf8)
        for invalid in [broken.file(body), fixture.file(firstBody)] {
            do { _ = try SharedVault(invalid); fatalError("署名の破損と本文の改変を拒む。") } catch SharedVaultError.signature {}
        }
    }

    private static func checkImportAttachments() throws {
        func document(_ rows: [String]) throws -> VaultDocument {
            try VaultDocument(Data((["{\"kind\":\"header\",\"schema\":2}"] + rows + ["{\"kind\":\"summary\"}"]).joined(separator: "\n").utf8))
        }
        let item = #"{"kind":"item","id":"a","status":"recovered","details":{}}"#
        let other = #"{"kind":"item","id":"b","status":"recovered","details":{}}"#
        let prefix = #"{"kind":"attachment","id":"x","parent_candidate":"A","vault_filename":"添付","vault_data_base64":"#
        let empty = prefix + "\"\"}"
        let second = empty.replacingOccurrences(of: "\"A\"", with: "\"b\"")
        let target = try document([second])
        let source = try document([item, empty, empty, other, second])
        let selected = ImportSelection(itemRow: 1, attachmentRows: [2])
        let one = try target.importing(from: source, selections: [selected])
        require(one.document.entries.count == 1 && one.document.attachments == 2 && one.document.linkedAttachments[2]?.map(\.id) == [3],
                "未選択の項目と添付を除き、孤立した添付を残す。")
        let both = try target.importing(from: source, selections: [selected, .init(itemRow: 4, attachmentRows: [5])])
        require(both.addedRows == [2, 4] && both.document.linkedAttachments[4]?.map(\.id) == [5],
                "複数の項目を取り込んでも、既存の孤立した添付を結び付けない。")
        for invalid: [ImportSelection] in [[], [selected, selected], [.init(itemRow: 2, attachmentRows: [])],
                                          [.init(itemRow: 1, attachmentRows: [2, 5])], [.init(itemRow: 1, attachmentRows: [99])]] {
            require((try? target.importing(from: source, selections: invalid)) == nil, "不正な行の選択を拒む。")
        }
        let duplicate = item.replacingOccurrences(of: "\"a\"", with: "\"A\"")
        for rows in [[item, empty, duplicate], [other, empty], [item, prefix + "\"%%%\"}"], [item, prefix + "null}"],
                     [item, #"{"kind":"attachment","parent_candidate":"a","candidate_base64":"YQ=="}"#],
                     [item, #"{"kind":"attachment","parent_candidate":"a","vault_data_base64":"YQ=="}"#],
                     [item, prefix + "\"\",\"path\":\"a/x\"}"], [item, prefix + "\"\",\"source_base64\":\"YQ==\"}"]] {
            let invalid = try document(rows)
            require((try? target.importing(from: invalid, selections: [selected])) == nil, "親が決まらない添付、壊れた添付、移行元の添付を拒む。")
        }

        func withSize(_ count: Int) throws -> ImportResult {
            let encoded = Data(repeating: 255, count: count).base64EncodedString()
            let full = try document([item, prefix + "\"\(encoded)\"}"])
            return try target.importing(from: full, selections: [selected])
        }
        let full = try withSize(AttachmentFile.limit).document
        let attachment = full.linkedAttachments[2]![0]
        let line = full.previewRecord(attachment, for: full.entries[0])!
        require(try VaultCodec.transform(4, line) == Data(repeating: 255, count: AttachmentFile.limit), "4 MiB の添付の内容を保つ。")
        do { _ = try withSize(AttachmentFile.limit + 1); fatalError("4 MiB を1バイト超える添付を拒む。") }
        catch VaultError.attachmentLimit {}

        // 同じ行を共有し、255 MiB 分のメモリを確保せずに取り込み後の大きさを検査する。
        var large = try document([item])
        let pending = try PendingAttachment(name: "大きな添付", data: Data(count: AttachmentFile.limit), parent: "a")
        _ = try large.changeAttachments(for: 1, adding: Array(repeating: pending, count: 47), removing: [])
        do {
            _ = try large.importing(from: full, selections: [.init(itemRow: 2, attachmentRows: [3])])
            fatalError("添付を含めて 255 MiB を超える取り込みを拒む。")
        } catch VaultError.attachmentCapacity {}
        require(large.entries.count == 1 && large.attachments == 47, "上限を超えたら取り込み先の文書を変えない。")
    }

    private static func checkImportBackups(in root: URL) throws {
        let storage = SharedVaultStorage(root: root.appendingPathComponent("取り込みの記録"), vaultID: VaultDocument.makeID())
        let file = root.appendingPathComponent("取り込みの試験.age")
        let versions = (0...12).map { Data([UInt8($0)]) }
        func save(_ i: Int, commit: (Data) throws -> Void = { _ in }) throws {
            let expected = i == 0 ? nil : SHA256.hash(data: versions[i - 1])
            try VaultFile.writeShared(versions[i], to: file, expected: expected, storage: storage, check: {}, commit: commit)
        }
        require(try storage.listBackups().isEmpty, "初めて保存する前の一覧は空になる。")
        for i in 0...10 { try save(i) }
        let old = try storage.listBackups()
        require(try old.map(storage.readBackup) == Array(versions.prefix(10).reversed()), "バックアップを新しい順に読む。")
        try storage.locked {
            do { _ = try storage.listBackups(); fatalError("保存中の一覧の取得を拒む。") } catch VaultError.busy {}
            do { _ = try storage.readBackup(old[0]); fatalError("保存中の読み取りを拒む。") } catch VaultError.busy {}
        }
        let link = "20000101-000000.age"
        try FileManager.default.createSymbolicLink(at: storage.backups.appendingPathComponent(link), withDestinationURL: file)
        require(try storage.listBackups() == old, "シンボリックリンクを一覧から除く。")
        for name in [link, ".kagitaba.lock", "./" + old[0], file.path] {
            do { _ = try storage.readBackup(name); fatalError("一覧にない名前を拒む。") } catch VaultError.unreadable {}
        }
        enum Failure: Error { case commit }
        do { try save(11) { _ in throw Failure.commit }; fatalError("記録の更新失敗を呼び出し元に伝える。") }
        catch Failure.commit {}
        require(try storage.listBackups().count == 11 && storage.readBackup(old[9]) == versions[0],
                "記録を更新できなければ最も古いバックアップを残す。")
        try save(12)
        require(try storage.listBackups().map(storage.readBackup) == Array(versions[2...11].reversed()), "記録を更新したあとは10世代を残す。")
        do { _ = try storage.readBackup(old[9]); fatalError("選択後に消えたバックアップを拒む。") } catch VaultError.unreadable {}
    }
}
