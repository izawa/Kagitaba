import AppKit
import CryptoKit

extension RoundTrip {
    // コピーした値の自動消去。試験専用の名前付きペーストボードを使う。
    @MainActor
    static func checkClipboard() async throws {
        let board = NSPasteboard(name: .init("org.izawa.Kagitaba.test.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let clipboard = Clipboard(pasteboard: board, lifetime: .milliseconds(200))
        clipboard.copy("架空の秘密")
        require(board.string(forType: .string) == "架空の秘密" && board.types?.contains(.init("org.nspasteboard.ConcealedType")) == true, "コピー")
        try await Task.sleep(for: .milliseconds(450))
        require(board.string(forType: .string) == nil, "期限後の消去")

        clipboard.copy("先の値")
        board.clearContents()
        board.setString("先の値", forType: .string)    // ほかのアプリが同じ文字列を書き込んだ場合
        try await Task.sleep(for: .milliseconds(450))
        require(board.string(forType: .string) == "先の値", "ほかのアプリの内容を消さない")

        clipboard.copy("一つ目")
        try await Task.sleep(for: .milliseconds(120))
        clipboard.copy("二つ目")
        try await Task.sleep(for: .milliseconds(120))
        require(board.string(forType: .string) == "二つ目", "再コピーで期限を延長")
        clipboard.clear()
        require(board.string(forType: .string) == nil, "明示的な消去")

        board.clearContents()
        board.setString("⌘C でコピーした値", forType: .string)
        clipboard.adoptCurrentContents()
        require(board.types?.contains(.init("org.nspasteboard.ConcealedType")) == true, "標準のコピーにも秘匿の型を付ける")
        try await Task.sleep(for: .milliseconds(450))
        require(board.string(forType: .string) == nil, "標準のコピーも期限後に消す")
    }

    // 自動ロック：未保存の編集がなければロックし、あれば画面だけを隠して編集を保つ。
    @MainActor
    static func checkAutoLock(at file: URL, original: Data, password: String) async throws {
        let board = NSPasteboard(name: .init("org.izawa.Kagitaba.test.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let session = VaultSession(clipboard: Clipboard(pasteboard: board))
        func settle() async throws { while session.busy { try await Task.sleep(for: .milliseconds(20)) } }
        try VaultFile.write(original, to: file, expected: nil)
        session.selectFile(file)
        session.unlock(password)
        try await settle()
        session.copy("架空の秘密")
        require(board.string(forType: .string) == "架空の秘密", "解除中のコピー")
        let requests = session.lockRequests
        session.requestAutoLock()
        require(session.document == nil && !session.screenLocked && board.string(forType: .string) == nil, "未保存がなければロックし、コピーを消す")
        require(session.lockRequests > requests, "ロック要求を画面に知らせる")

        session.unlock(password)
        try await settle()
        session.selectFirstItem()
        session.startEdit(reveal: true)
        require(session.draft?.reveal == true, "値を表示していた項目の編集は、値を表示して始める")
        session.draft = nil
        session.startEdit()
        guard let draft = session.draft else { fatalError("編集開始") }
        require(!draft.reveal, "値を伏せていた項目の編集は、値を伏せて始める")
        draft.title = "入力途中の題名"
        session.requestAutoLock()
        require(session.screenLocked && session.document != nil && session.draft === draft && session.presentedDraft == nil, "編集シートを閉じて Draft を残す")
        session.dismissPresentedDraft()
        require(session.draft === draft, "隠している間にシートが閉じても Draft を残す")
        session.startEdit()
        session.save(asCopy: false)
        require(session.draft === draft && !session.busy, "画面を隠しているあいだは操作を受け付けない")
        session.resume("誤り")
        require(session.screenLocked && session.message != nil, "誤ったパスフレーズ")
        session.message = nil
        session.resume(password)
        require(!session.screenLocked && session.presentedDraft === draft && draft.title == "入力途中の題名", "解除後にシートを再び開く")
        try session.apply(draft)
        session.requestAutoLock()
        require(session.screenLocked && session.dirty && session.draft == nil, "未保存の編集を保つ")
        // 未保存の編集だけを隠しているあいだも、保存・編集・コピー・破棄を受け付けない。
        session.save(asCopy: false)
        session.startEdit()
        session.copy("隠している間のコピー")
        require(!session.busy && session.draft == nil && board.string(forType: .string) == nil && !session.canClose(), "隠している間の操作")
        require(try VaultFile.read(file) == original, "隠している間に保存しない")
        session.resume(password)

        // 保存中の要求は、保存の完了後に処理する。保存で未保存がなくなればロックする。
        session.save(asCopy: false)
        session.requestAutoLock()
        require(session.screenLocked && session.document != nil, "保存中はまず画面を隠す")
        try await settle()
        require(session.document == nil && !session.screenLocked, "保存後にロック")
        let saved = try VaultDocument(VaultCodec.transform(1, VaultFile.read(file), Data(password.utf8)))
        require(saved.entries.contains { $0.title == "入力途中の題名" }, "自動ロック前の編集を保存")

        // 処理結果の表示中に自動ロックしても、その表示を残す。
        session.unlock(password)
        try await settle()
        session.message = "処理結果"
        session.requestAutoLock()
        require(session.document == nil && session.message == "処理結果", "自動ロック後も処理結果を残す")
        session.message = nil

        // パスフレーズの変更中に自動ロックしても、変更の結果を伝える。
        session.unlock(password)
        try await settle()
        let replacement = "自動ロック試験の新しい合言葉"
        session.beginPassphraseChange()
        session.changePassphrase(replacement, confirmation: replacement)
        session.requestAutoLock()
        try await settle()
        require(session.document == nil && session.message == "パスフレーズを変更しました。", "ロック後も変更の結果を残す")
        _ = try VaultCodec.transform(1, VaultFile.read(file), Data(replacement.utf8))
    }

    // 完全削除と検索範囲。
    static func checkRemovalAndSearch() throws {
        func line(_ value: [String: Any]) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
        }
        let login: [String: Any] = ["fields": [["designation": "username", "value": ""],
                                               ["designation": "username", "value": "alice@example.invalid"],
                                               ["designation": "password", "value": "架空のパスワード"]]]
        let rows = try [
            line(["kind": "header", "schema": 2]),
            line(["kind": "item", "id": "P", "status": "recovered", "deleted": true, "details": login, "vault_title": "削除する項目"]),
            line(["kind": "attachment", "id": "PA", "parent_candidate": "p", "path": "a/default/files/P/PA",
                  "candidate_base64": Data("消える添付".utf8).base64EncodedString()]),
            line(["kind": "definition", "id": "PA", "parent_candidate": "P", "path": "a/default/files/P/PA.def"]),
            line(["kind": "icon", "id": "PA", "parent_candidate": "P", "path": "a/default/files/P/PA.icn"]),
            // 救出時に親を決められなかった添付は、画面で関連付けないので削除もしない。
            line(["kind": "attachment", "id": "PX", "parent_candidate": "P", "path": "a/default/files/P/PX", "issues": ["attachment_parent_unresolved"]]),
            line(["kind": "item", "id": "Q", "status": "recovered", "details": [:], "vault_title": "残る項目", "vault_url": "https://example.invalid"]),
            line(["kind": "item", "id": "D", "status": "recovered", "deleted": true, "details": [:]]),
            line(["kind": "item", "id": "D", "status": "recovered", "details": [:]]),
            line(["kind": "attachment", "id": "DA", "parent_candidate": "D", "path": "a/default/files/D/DA", "issues": ["attachment_parent_unresolved"]]),
            // 同じ親候補・識別子でも、別のディレクトリにある定義は削除しない。
            line(["kind": "definition", "id": "PA", "parent_candidate": "P", "path": "other/P/PA.def"]),
            line(["kind": "attachment", "id": "QA", "parent_candidate": "Q", "path": "a/default/files/Q/QA",
                  "candidate_base64": Data("残る添付".utf8).base64EncodedString()]),
            line(["kind": "future", "raw": 1]),
            line(["kind": "summary", "summary": ["items": 4]])
        ]
        var doc = try VaultDocument(Data((rows.joined(separator: "\n") + "\n").utf8))
        let p = doc.entries[0], q = doc.entries[1]
        require(p.usernames == ["", "alice@example.invalid"] && p.matches("ALICE") && q.matches("example.invalid") && q.matches("残る"), "検索の対象")
        require(!p.matches("架空のパスワード"), "パスワードは検索しない")
        do { try doc.remove(q.id); fatalError("ゴミ箱にない項目を削除") } catch VaultError.format {}

        try doc.remove(p.id)
        var expected = rows
        expected.removeSubrange(1...4)
        require(String(decoding: try doc.serialized(), as: UTF8.self) == expected.joined(separator: "\n") + "\n", "項目と添付・定義の行だけを取り除く")
        guard let kept = doc.entries.first(where: { $0.uuid == "Q" }), let file = doc.linkedAttachments[kept.id]?.first,
              let record = doc.previewRecord(file, for: kept) else { fatalError("残った項目の添付") }
        require(String(data: record, encoding: .utf8)?.contains(Data("残る添付".utf8).base64EncodedString()) == true, "削除後の行番号で添付を開く")

        // UUID が重複する項目では、添付の持ち主を決められないので添付の行を残す。
        let duplicate = doc.entries.first { $0.uuid == "D" && $0.deleted }!
        try doc.remove(duplicate.id)
        require(String(decoding: try doc.serialized(), as: UTF8.self).contains(#""id":"DA""#), "重複 UUID の添付を残す")
        let remaining = doc.entries.first { $0.uuid == "D" }!
        require(doc.linkedAttachments[remaining.id] == nil, "親を決められなかった添付を、残った項目に割り当て直さない")
        // JSONSerialization は "/" を "\/" と書くので、行を読み直して確かめる。
        let paths = try doc.serialized().split(separator: 10).compactMap { (try JSONSerialization.jsonObject(with: Data($0)) as? [String: Any])?["path"] as? String }
        require(paths.contains("other/P/PA.def"), "別ディレクトリの定義を残す")

        let huge = #"{"kind":"item","id":"H","status":"recovered","future":1e999,"details":{"other":1e999,"fields":[null,{"designation":"username","value":"carol"}]}}"#
        let parsed = try VaultDocument(Data(([#"{"kind":"header","schema":2}"#, huge, #"{"kind":"summary"}"#].joined(separator: "\n") + "\n").utf8))
        require(parsed.entries[0].usernames == ["carol"], "解釈できない数値があってもユーザー名を読む")

        var edited = try VaultDocument(Data((rows.joined(separator: "\n") + "\n").utf8))
        try edited.change(edited.entries[0].id, .init(fields: [.init(path: ["fields", "0", "value"], value: "bob")]))
        require(edited.entries[0].usernames.first == "bob" && edited.entries[0].matches("bob"), "編集後のユーザー名で検索")
    }
}
