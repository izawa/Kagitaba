import Foundation
import CryptoKit

extension RoundTrip {
    static func checkSharedRoster() throws {
        try checkSharedMember()
        let a = try SharedTestKey(), b = try SharedTestKey(), c = try SharedTestKey(), d = try SharedTestKey()
        let e = try SharedTestKey(), f = try SharedTestKey(), g = try SharedTestKey(), replacement = try SharedTestKey()
        let signer = P256.Signing.PrivateKey(), second = P256.Signing.PrivateKey(), third = P256.Signing.PrivateKey()
        let originalKey = signer.publicKey.x963Representation
        let nextKey = P256.Signing.PrivateKey().publicKey.x963Representation
        func sign(_ data: Data) throws -> Data { try signer.signature(for: data).rawRepresentation }

        let item = #"{"kind":"item", "status":"recovered","id":"A1","vault_title":"架空の項目","details":{"extra":9007199254740993}}"#
        let attachment = #"{"kind":"attachment","id":"B1","parent_candidate":"A1","vault_filename":"添付.txt", "vault_data_base64":"YWJj"}"#
        let body = SharedFixture.body(members: [("A", "editor", a.recipient), ("B", "editor", b.recipient),
                                                ("C", "viewer", c.recipient), ("D", "editor", d.recipient),
                                                ("E", "viewer", e.recipient)], items: [item, attachment])
        var fixture = SharedFixture()
        try fixture.append(signer: "A", key: signer, editors: [SharedFixture.editor("B", second), SharedFixture.editor("A", signer),
                                                               SharedFixture.editor("D", third)], body: body)
        let vault = try SharedVault(fixture.file(body))
        let current = SharedRoster(vault)
        require(current.members[0].signingKey == originalKey && !current.members[2].isEditor, "ID で編集者と名簿を照合する")
        func validate(_ draft: SharedRoster) throws -> ValidatedRoster {
            try draft.validated(against: vault, signerID: "A", signerKey: originalKey)
        }
        func rejects(_ reason: String, _ edit: (inout SharedRoster) -> Void) throws {
            var draft = current
            edit(&draft)
            do { _ = try validate(draft); fatalError(reason) }
            catch is SharedVaultError {} catch is SharedKeyError {}
        }
        try rejects("空の名簿を受け付けた") { $0.members.removeAll() }
        try rejects("編集者のいない名簿を受け付けた") { $0.members.removeAll(where: \.isEditor) }
        try rejects("同じ ID を受け付けた") {
            $0.members.append(.init(id: "A", name: "別人", email: "", recipient: g.recipient))
        }
        try rejects("同じ復号用の公開鍵を受け付けた") { $0.replaceRecipient(id: "C", a.recipient) }
        try rejects("同じ署名用の公開鍵を受け付けた") { $0.setSigningKey(id: "C", originalKey) }
        try rejects("自分を外せた") { $0.remove(id: "A") }
        try rejects("自分を閲覧者に変えられた") { $0.setSigningKey(id: "A", nil) }
        try rejects("自分の復号用の公開鍵を変更できた") { $0.replaceRecipient(id: "A", replacement.recipient) }
        try rejects("不正な復号用の公開鍵を登録できた") { $0.replaceRecipient(id: "C", c.badChecksum) }
        try rejects("不正な署名用の公開鍵を登録できた") { $0.setSigningKey(id: "C", Data(repeating: 0, count: 65)) }
        try rejects("空の名前を登録できた") { $0.members[1].name = "" }
        try rejects("制御文字を含むメールアドレスを登録できた") { $0.members[2].email = "\u{202e}" }
        for (id, key) in [("A", second.publicKey.x963Representation), ("C", originalKey)] {
            do {
                _ = try current.validated(against: vault, signerID: id, signerKey: key)
                fatalError("変更前の編集者にない ID と署名用の公開鍵の組を受け付けた")
            } catch SharedVaultError.noSigner {}
        }

        // 保存を止めてもらうのは、権限を取り消すときだけ。
        func pause(_ edit: (inout SharedRoster) -> Void) -> (SharedRoster.Revocation, Bool) {
            var draft = current
            edit(&draft)
            return (draft.revocation(from: current), draft.needsSavePause(from: current, me: "A"))
        }
        let none = SharedRoster.Revocation(), reading = SharedRoster.Revocation(reading: true)
        let signing = SharedRoster.Revocation(signing: true), both = SharedRoster.Revocation(reading: true, signing: true)
        let promoted = P256.Signing.PrivateKey().publicKey.x963Representation
        for (reason, edit, expected) in [
            ("閲覧者を足す", { (r: inout SharedRoster) in r.add(name: "架空の F", email: "", recipient: f.recipient) }, none),
            ("編集者を足す", { $0.add(name: "架空の G", email: "", recipient: g.recipient, signingKey: promoted) }, none),
            ("閲覧者を編集者にする", { $0.setSigningKey(id: "C", promoted) }, none),
            ("名札を直す", { $0.members[2].name = "架空の C2" }, none),
            ("閲覧者を外す", { $0.remove(id: "C") }, reading),
            ("閲覧者の復号用の鍵を入れ替える", { $0.replaceRecipient(id: "C", replacement.recipient) }, reading),
            ("編集者を閲覧者にする", { $0.setSigningKey(id: "B", nil) }, signing),
            ("編集者の署名用の鍵を入れ替える", { $0.setSigningKey(id: "B", promoted) }, signing),
            ("自分の署名用の鍵を入れ替える", { $0.setSigningKey(id: "A", nextKey) }, signing),
            ("編集者を外す", { $0.remove(id: "D") }, both),
            ("足すのと外すのを一緒に確定する", { $0.add(name: "架空の F", email: "", recipient: f.recipient); $0.remove(id: "E") }, reading),
            ("足した人を確定の前に外す", { $0.remove(id: $0.add(name: "架空の F", email: "", recipient: f.recipient)) }, none),
            // 同じ人を外して同じ鍵で足し直すと、新しい ID になるので、外したものとして扱う。
            ("外して同じ鍵で足し直す", { $0.remove(id: "C"); $0.add(name: "架空の C", email: "", recipient: c.recipient) }, reading),
        ] as [(String, (inout SharedRoster) -> Void, SharedRoster.Revocation)] {
            let (revocation, needs) = pause(edit)
            require(revocation == expected && needs == !expected.isEmpty, "保存の停止の判定：" + reason)
        }
        // ほかに編集者がいなければ、取り消すときも止めてもらう相手がいない。
        var soleEditor = current
        soleEditor.setSigningKey(id: "B", nil)
        soleEditor.remove(id: "D")
        var removeViewer = soleEditor
        removeViewer.remove(id: "C")
        require(!removeViewer.needsSavePause(from: soleEditor, me: "A") && removeViewer.revocation(from: soleEditor) == reading,
                "ほかに編集者がいないときは、保存の停止を求めない")
        // 外す編集者も、同期の前なら古い名簿で保存できるので、止めてもらう相手に数える。
        var onlyOther = soleEditor
        onlyOther.setSigningKey(id: "B", second.publicKey.x963Representation)
        var removeOther = onlyOther
        removeOther.remove(id: "B")
        require(removeOther.needsSavePause(from: onlyOther, me: "A"), "外す編集者しかほかにいないときも、保存の停止を求める")

        var draft = current
        draft.remove(id: "D")
        draft.remove(id: "E")
        draft.setSigningKey(id: "B", nil)
        draft.setSigningKey(id: "C", P256.Signing.PrivateKey().publicKey.x963Representation)
        draft.setSigningKey(id: "A", nextKey)
        draft.replaceRecipient(id: "B", replacement.recipient)
        draft.members[1].name = "変更後"
        draft.members[1].email = "new@example.org"
        let viewer = draft.add(name: "閲覧者", email: "", recipient: f.recipient)
        let editor = draft.add(name: "編集者", email: "", recipient: g.recipient,
                               signingKey: P256.Signing.PrivateKey().publicKey.x963Representation)
        require(viewer != editor && [viewer, editor].allSatisfy { $0.count == 32 && $0.allSatisfy(\.isHexDigit) && $0 == $0.uppercased() },
                "追加した2人に異なる大文字の16進数32桁の ID を割り当てる")
        let roster = try validate(draft)
        let content = try vault.document.sharedContent()
        let plain = try vault.appending(content: content, roster: roster, signer: "A", sign: sign)
        let next = try SharedVault(plain)
        require(next.latest.generation == 2 && next.signedLines.starts(with: vault.signedLines), "名簿の変更を1世代にまとめる")
        require(next.latest.signerKey == originalKey.base64EncodedString() && next.latest.editors[0].key == nextKey.base64EncodedString(),
                "自分の署名用の公開鍵を変更する世代に旧鍵で署名する")
        require(SharedRoster(next).members == draft.members, "変更した名前、メールアドレス、公開鍵、役割を読み戻す")
        require(next.latest.editors.map(\.id) == ["A", "C", editor] && next.members.filter(\.isEditor).map(\.id) == ["A", "C", editor],
                "名簿と署名を認める編集者が一致する")
        require(try next.document.sharedContent() == Data((item + "\n" + attachment + "\n").utf8), "項目と添付の行をバイト単位で保つ")

        let recipients = Data(next.members.map(\.recipient).joined(separator: "\n").utf8)
        let cipher = try VaultCodec.transform(7, plain, recipients)
        for key in [a, replacement, c, f, g] {
            require(try VaultCodec.transform(8, cipher, key.identity) == plain, "変更後のメンバー全員が開ける")
        }
        for key in [b, d, e] {
            do { _ = try VaultCodec.transform(8, cipher, key.identity); fatalError("外した人の鍵か交換前の鍵で開けた") }
            catch VaultError.unlock {}
        }

        var alone = current
        alone.setSigningKey(id: "B", nil)
        alone.remove(id: "D")
        let one = try SharedVault(vault.appending(content: content, roster: validate(alone), signer: "A", sign: sign))
        require(one.latest.editors.map(\.id) == ["A"], "編集者が1人になる変更を保存する")
        do {
            _ = try draft.validated(against: one, signerID: "A", signerKey: originalKey)
            fatalError("別の世代で編集を始めた名簿を受け付けた")
        } catch SharedVaultError.rosterChanged {}
        do {
            _ = try one.appending(content: content, signer: "B") { _ in fatalError("閲覧者の署名を求めた") }
            fatalError("閲覧者が世代を追加できた")
        } catch SharedVaultError.noSigner {}
        for (source, id) in [(one, "A"), (vault, "B")] {
            do {
                _ = try source.appending(content: content, roster: roster, signer: id) { _ in fatalError("別の世代か署名者で署名を始めた") }
                fatalError("検証した名簿を別の世代か署名者に流用できた")
            } catch SharedVaultError.rosterChanged {}
        }
    }
}
