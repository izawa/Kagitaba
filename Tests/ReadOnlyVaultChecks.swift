import AppKit
import CryptoKit

extension RoundTrip {
    @MainActor
    static func checkReadOnlyVault(at url: URL) throws {
        let key = P256.Signing.PrivateKey()
        let recipient = "age1" + String(repeating: "q", count: 58)
        let body = SharedFixture.body(members: [("A1", "editor", recipient)], items: [
            #"{"kind":"item","status":"recovered","id":"A","vault_title":"試験","vault_category":"webforms.WebForm","vault_url":"https://login.example.com","details":{"fields":[{"name":"username","value":"alice"},{"name":"password","value":"pw-a"}]}}"#,
            #"{"kind":"attachment","id":"B","parent_candidate":"A","vault_filename":"試験.txt","vault_data_base64":"YWJj"}"#,
            #"{"kind":"item","status":"recovered","id":"C","deleted":true,"details":{}}"#,
            #"{"kind":"item","status":"recovered","id":"D","issues":["deletion_conflict"],"details":{}}"#
        ])
        var fixture = SharedFixture()
        try fixture.append(signer: "A1", key: key, editors: [SharedFixture.editor("A1", key)], body: body)
        let data = fixture.file(body)
        let vault = try SharedVault(data)
        let board = NSPasteboard(name: .init("org.izawa.Kagitaba.test.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let session = VaultSession(clipboard: Clipboard(pasteboard: board), biometrics: FakeBiometrics().gate,
                                   writeArchive: { _, _, _, _ in fatalError("閲覧のみの保管庫を書き込んだ") })
        session.selectFile(url)
        session.adopt(vault, at: url, version: SHA256.hash(data: data))
        require(!session.canModify && session.readiness == .ready, "共有保管庫を閲覧のみで開けなかった")
        let generation = session.vaultGeneration
        let original = try vault.document.serialized()
        guard let doc = session.document, let entry = doc.entries.first, entry.editable,
              let file = doc.linkedAttachments[entry.id]?.first, file.source == .vault,
              let trash = doc.entries.first(where: { $0.shelf == .trash }),
              let pending = doc.entries.first(where: { $0.undetermined }) else { fatalError("試験用の項目か添付がない") }
        session.selection = entry.id
        require(doc.previewRecord(file, for: entry) != nil, "添付をプレビューできない")
        require(session.copy(entry.title) && board.string(forType: .string) == entry.title, "値をコピーできない")
        session.startEdit()
        session.startEdit(raw: true)
        session.startEdit(new: .login)
        require(session.draft == nil, "編集か新規作成が始まった")

        // GUI を通さずに変更済みの下書きを渡しても、添付の変更と下書きの適用を拒む。
        let draft = Draft(row: entry.id, title: entry.title, website: entry.website, details: try doc.details(entry.id),
                          rawMode: false, uuid: entry.uuid, attachments: [file])
        draft.title = "変更後"
        session.draft = draft
        session.chooseAttachment()
        session.confirmRemoval(file)
        session.readAttachment(url)
        require(!session.busy && !session.sheetOpen && draft.addedAttachments.isEmpty && draft.removedAttachments.isEmpty && draft.error.isEmpty,
                "添付の変更が始まった")
        do { try session.apply(draft); fatalError("下書きを適用した") } catch VaultError.readOnly {}
        session.dismissPresentedDraft()
        require(session.draft == nil, "下書きを取り消せない")

        session.setDeleted(true)
        session.selection = trash.id
        session.setDeleted(false)
        session.removeFromVault()
        session.selection = pending.id
        session.setDeleted(false)
        require(!session.canChangePassphrase && !session.canToggleTouchIDUnlock, "パスフレーズか Touch ID の設定を変更できる")
        session.beginPassphraseChange()
        session.changePassphrase("変更後", confirmation: "変更後", removeBackups: true)
        require(!session.changingPassphrase && !session.busy, "パスフレーズの変更が始まった")
        session.save(asCopy: false)
        session.save(asCopy: true)
        require(!session.busy && session.url == url, "保存が始まった")

        checkReadOnlyApproval(session, entry: entry)
        require(try session.document?.serialized() == original && !session.dirty && session.vaultGeneration == generation,
                "閲覧のみの保管庫が変わった")
        session.lock()
        require(session.readiness == .locked && session.shared == nil && session.document == nil, "共有保管庫をロックできない")
    }

    @MainActor
    private static func checkReadOnlyApproval(_ session: VaultSession, entry: Entry) {
        let other = LoginOrigin(request: "https://other.example.com")!
        require(!session.startNewLogin(for: other) && session.draft == nil, "新しいログインの下書きが開いた")
        require(!session.addLoginOrigin(other, row: entry.id, uuid: entry.uuid), "ログイン先を追加した")

        var request: ApprovalRequest?
        var answer: (@MainActor (ApprovalAnswer) -> Bool)?
        let approval = BrowserApproval(session: session, present: { shown, done in
            request = shown
            answer = done
            return {}
        }, checkIdle: {}, after: { _, _ in })
        let r = "0123456789abcdef-_RQ"
        func prepare(_ origin: String) -> FakeConnection {
            request = nil
            answer = nil
            let connection = FakeConnection()
            let json = #"{"v":2,"op":"prepare","r":"\#(r)","origin":"\#(origin)","fields":"both"}"#
            approval.receive(Data(json.utf8), from: connection)
            require(request?.canModify == false && request?.loadAddable().isEmpty == true, "承認パネルで項目を変更できる")
            return connection
        }
        for action in [ApprovalAnswer.addOrigin(row: entry.id, uuid: entry.uuid), .createItem] {
            let connection = prepare(other.text)
            require(request?.candidates.isEmpty == true && answer?(action) == false, "承認パネルからの変更を受け付けた")
            require(connection.closed && connection.last == "cancelled" && session.draft == nil, "変更の要求を取り消さなかった")
        }
        let connection = prepare(entry.website)
        require(request?.candidates.map(\.row) == [entry.id], "入力候補が変わった")
        require(answer?(.approve(row: entry.id)) == true && connection.last == "approved", "入力を承認できない")
        approval.receive(Data(#"{"v":2,"op":"take","r":"\#(r)"}"#.utf8), from: connection)
        require(connection.replies.last == BrowserReply(status: "fill", r: r, username: "alice", password: "pw-a"), "承認した値を入力できない")
    }
}
