import Foundation
import CryptoKit
import os

extension RoundTrip {
    /// 鍵の作り方を知っている署名用の鍵の置き場所。署名用の鍵は、決まった P-256 の鍵にする。
    static func knownSigning(_ secret: P256.Signing.PrivateKey) -> SharedSigningStore {
        let signer = SharedSigner(publicKey: secret.publicKey.x963Representation) { try secret.signature(for: $0).rawRepresentation }
        let stored = OSAllocatedUnfairLock<[SharedKey: SharedSigner]>(initialState: [:])
        return SharedSigningStore(available: { true }, load: { key in stored.withLock { $0[key] } }, create: { key in
            stored.withLock { $0[key] = signer }
            return signer
        })
    }

    // 編集者が共有用の保管庫を開いて保存し、閲覧者が新しい世代を開く。保存の競合、作業控え、記録を合わせる操作も確かめる。
    @MainActor
    static func checkSharedSave(in root: URL) async throws {
        let pass = "鍵を守る架空の合言葉"
        let editorKeys = SharedKeyStore(root: root.appendingPathComponent("編集者の Mac", isDirectory: true))
        let viewerKeys = SharedKeyStore(root: root.appendingPathComponent("閲覧者の Mac", isDirectory: true))
        let ka = try editorKeys.create(.x25519, passphrase: Data(pass.utf8)).0
        let kc = try viewerKeys.create(.x25519, passphrase: Data(pass.utf8)).0
        let secret = P256.Signing.PrivateKey()
        let signing = knownSigning(secret)
        _ = try signing.create(ka)
        let sign = { (message: Data) throws -> Data in try secret.signature(for: message).rawRepresentation }

        // 第1世代: A が編集者、C が閲覧者。
        let members = [SharedMember(id: "A1", name: "架空の担当者", email: "a@example.org", role: "editor", recipient: ka.recipient),
                       SharedMember(id: "C1", name: "架空の閲覧者", email: "c@example.org", role: "viewer", recipient: kc.recipient)]
        var fixture = SharedFixture()
        let body = SharedFixture.body(members: members.map { ($0.id, $0.role, $0.recipient) })
        try fixture.append(signer: "A1", key: secret, editors: [SharedFixture.editor("A1", secret)], body: body)
        let folder = root.appendingPathComponent("共有フォルダ", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = folder.appendingPathComponent("勉強会.age")
        let everyone = Data("\(ka.recipient)\n\(kc.recipient)".utf8)
        try VaultCodec.transform(7, fixture.file(body), everyone).write(to: file)

        let trustA = SharedTrustStore.memory()
        let a = VaultSession(sharedKeys: editorKeys, sharedTrust: trustA, sharedSigning: signing)
        func settle(_ session: VaultSession) async throws { while session.busy { try await Task.sleep(for: .milliseconds(20)) } }
        a.selectFile(file)
        a.unlock(pass)
        try await settle(a)
        a.acceptTrust()
        require(a.canModify && !a.isPersonal && a.canModifyFromBrowser && a.shared?.editable == true, "編集者として開く")
        require(a.message == SharedVaultError.soleEditor.errorDescription, "編集者が1人なら警告する")
        a.message = nil

        // Chrome の承認のパネルからは、編集者が項目を作れる。名簿の変更や取り込みのシートを出しているあいだは、秘密を渡さない。
        let origin = LoginOrigin(request: "https://sns.example.org")!
        let browserGeneration = a.vaultGeneration
        a.beginSharedOperation(.members)
        require(a.readiness == .busy && a.vaultGeneration != browserGeneration && !a.startNewLogin(for: origin), "名簿の変更のあいだは Chrome に応じない")
        a.endSharedOperation()
        a.showingMembers = true
        require(a.readiness == .busy, "メンバーの確認のあいだは Chrome に応じない")
        a.showingMembers = false

        // 項目を足して保存する。保存は利用者が行う。共有フォルダには保管庫のほかに何も作らない。
        require(a.readiness == .ready && a.startNewLogin(for: origin) && a.draft?.website == origin.text, "Chrome から新しい項目の下書きを作る")
        a.draft?.title = "勉強会のSNS"
        try a.apply(a.draft!)
        require(a.dirty && a.shared?.generation == 1, "Chrome からの書き換えでは自動で保存しない")
        a.save(asCopy: true)
        require(!a.busy && a.dirty, "共有用では別名で保存しない")
        a.save(asCopy: false)
        try await settle(a)
        require(!a.dirty && a.shared?.generation == 2 && a.message == nil, "第2世代を保存する: \(a.message ?? "")")
        require(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["勉強会.age"], "共有フォルダに保管庫だけを置く")
        let storage = SharedVaultStorage(root: editorKeys.root, vaultID: fixture.vaultID)
        require(try FileManager.default.contentsOfDirectory(atPath: storage.backups.path).filter { $0.hasSuffix(".age") }.count == 1,
                "前の世代をこの Mac のバックアップに残す")
        require(try trustA.load(fixture.vaultID)?.generation == 2, "記録を第2世代に進める")

        // 閲覧者は、新しい世代を閲覧のみで開ける。
        let trustC = SharedTrustStore.memory()
        let c = VaultSession(sharedKeys: viewerKeys, sharedTrust: trustC, sharedSigning: .memory())
        c.selectFile(file)
        c.unlock(pass)
        try await settle(c)
        c.acceptTrust()
        require(!c.canModify && c.shared?.generation == 2 && c.document?.entries.map(\.title) == ["勉強会のSNS"], "閲覧者が新しい世代を開く")

        // 署名用の鍵のない Mac では、編集者の鍵でも閲覧のみで開く。
        let moved = VaultSession(sharedKeys: editorKeys, sharedTrust: .memory(), sharedSigning: .memory())
        moved.selectFile(file)
        moved.unlock(pass)
        try await settle(moved)
        moved.acceptTrust()
        require(!moved.canModify && moved.shared?.editable == false, "署名用の鍵がなければ閲覧のみ")

        // バックアップのフォルダにある世代は、編集者の鍵でも閲覧のみで開く。直接そこへ保存もしない。
        let backupFile = storage.backups.appendingPathComponent(try FileManager.default.contentsOfDirectory(atPath: storage.backups.path)
            .first { $0.hasSuffix(".age") }!)
        let inBackups = VaultSession(sharedKeys: editorKeys, sharedTrust: .memory(), sharedSigning: signing)
        inBackups.selectFile(backupFile)
        inBackups.unlock(pass)
        try await settle(inBackups)
        inBackups.acceptTrust()
        require(inBackups.shared?.generation == 1 && !inBackups.canModify, "バックアップは閲覧のみで開く")
        do {
            try VaultFile.writeShared(Data("x".utf8), to: backupFile, expected: SHA256.hash(data: try VaultFile.read(backupFile)), storage: storage,
                                      check: {}, commit: { _ in })
            fatalError("バックアップのフォルダに保存した")
        } catch VaultError.write {}

        // 編集を残したまま自動ロックし、鍵のパスフレーズで戻る。
        a.setDeleted(true)
        require(a.dirty, "編集する")
        a.requestAutoLock()
        require(a.screenLocked, "編集を残して画面だけをロックする")
        a.resume("誤り")
        require(a.screenLocked, "誤ったパスフレーズでは戻らない")
        a.resume(pass)
        require(!a.screenLocked && a.dirty, "鍵のパスフレーズで戻る")

        // 編集中に、別の保存で本体が置き換わった。上書きせずに止め、作業控えを書き出せる。
        let replaced = try VaultFile.read(file)
        let other = try VaultCodec.transform(7, try VaultCodec.transform(8, replaced, kc.identityForTest(viewerKeys, pass)), everyone)
        try other.write(to: file)
        a.save(asCopy: false)
        try await settle(a)
        let untouched = try VaultFile.read(file) == other
        require(a.dirty && a.message == SharedVaultError.staleRecord.errorDescription && untouched, "保存の競合で止める")
        a.message = nil
        a.saveWorkingCopy()
        try await settle(a)
        let copies = try FileManager.default.contentsOfDirectory(atPath: storage.directory.path).filter { $0.hasPrefix("作業控え-") }
        require(copies.count == 1, "作業控えを書き出す")
        let copy = try VaultDocument(VaultCodec.transform(1, VaultFile.read(storage.directory.appendingPathComponent(copies[0])), Data(pass.utf8)))
        require(copy.entries.first?.deleted == true, "作業控えに未保存の編集が入る")

        // 開き直して保存し、第3世代を記録する。
        a.lock()
        a.unlock(pass)
        try await settle(a)
        require(a.shared?.generation == 2 && a.pendingTrust == nil, "同じ世代は確かめずに開く")
        a.setDeleted(true)
        a.save(asCopy: false)
        try await settle(a)
        require(a.shared?.generation == 3, "第3世代を保存する: \(a.message ?? "")")
        c.lock()
        c.unlock(pass)
        try await settle(c)
        require(c.shared?.generation == 3, "閲覧者が第3世代を受け入れる")

        // 作成のシートを出したまま自動ロックすると、シートを閉じ、あとから作成の要求が来ても作らない。
        let creator = VaultSession(sharedKeys: editorKeys, sharedTrust: .memory(), sharedSigning: signing)
        creator.beginCreateShared()
        require(creator.creatingShared && creator.keysForCreatingShared() == [ka], "署名用の鍵のある鍵だけを選べる")
        creator.requestAutoLock()
        require(!creator.creatingShared, "自動ロックで作成のシートを閉じる")
        creator.createSharedVault(key: ka, passphrase: pass, name: "架空", email: "a@example.org")
        require(creator.url == nil && !creator.busy, "ロックのあとの作成の要求は受け付けない")

        // 第2世代から分かれた、自分の署名だけの別の履歴に置き換わった。記録を合わせて開ける。
        let second = try SharedVault(try VaultCodec.transform(8, other, editorKeys.identity(of: ka, passphrase: Data(pass.utf8))))
        let branch = try second.appending(content: second.document.sharedContent(), signer: "A1", sign: sign)
        try VaultCodec.transform(7, branch, everyone).write(to: file)
        a.lock()
        a.unlock(pass)
        try await settle(a)
        require(a.document == nil && a.pendingTrust?.aligned == true && a.pendingTrust?.reason == SharedVaultError.conflict(generation: 3).errorDescription,
                "自分の署名だけを捨てる競合は、記録を合わせられる")
        a.acceptTrust()
        let alignedRecord = try trustA.load(fixture.vaultID)?.digest == SharedVault(branch).latest.digest
        require(a.shared?.generation == 3 && alignedRecord, "記録を合わせて開く")

        // 閲覧者の Mac では、同じ食い違いを担当者との照らし合わせで解く。
        c.lock()
        c.unlock(pass)
        try await settle(c)
        require(c.document == nil && c.pendingTrust?.aligned == false && c.pendingTrust?.reason != nil, "閲覧者は照らし合わせ直す")
        require(c.pendingTrust?.comparison == "開いたファイル: 第3世代（署名: 架空のA1、このファイルの名簿による）\nこの Mac の記録: 第3世代（署名: 架空のA1）",
                "記録とファイルの世代と署名者を並べる: \(c.pendingTrust?.comparison ?? "")")
        // シートを出しているあいだに記録が変わったときは、開かずに止める。
        let before = try trustC.load(fixture.vaultID)!
        var moved3 = before
        moved3.generation += 1
        try trustC.save(fixture.vaultID, moved3)
        c.acceptTrust()
        let kept = try trustC.load(fixture.vaultID) == moved3
        require(c.document == nil && c.message == SharedVaultError.recordChanged.errorDescription && kept,
                "照らし合わせのあいだに変わった記録は上書きしない")
        try trustC.save(fixture.vaultID, before)
        c.message = nil
        c.unlock(pass)
        try await settle(c)
        c.acceptTrust()
        let replacedRecord = try trustC.load(fixture.vaultID)
        let branchDigest = try SharedVault(branch).latest.digest
        require(c.shared?.generation == 3 && replacedRecord?.digest == branchDigest && replacedRecord?.localKey == nil,
                "照らし合わせ直すと、記録を開いた世代に置き換える")
        c.lock()
        c.unlock(pass)
        try await settle(c)
        require(c.pendingTrust == nil && c.shared?.generation == 3, "置き換えた記録の続きとして開く")
    }
}

extension RoundTrip {
    /// 記録を合わせてよいかの判定。捨てる世代に自分以外の署名があるとき、第1世代が違うとき、署名用の鍵が違うときは合わせない。
    static func checkSharedAlign() throws {
        let a = P256.Signing.PrivateKey(), b = P256.Signing.PrivateKey()
        let ka = a.publicKey.x963Representation.base64EncodedString(), kb = b.publicKey.x963Representation.base64EncodedString()
        let ra = "age1" + String(repeating: "q", count: 58), rb = "age1" + String(repeating: "p", count: 58)
        let editors = [SharedFixture.editor("A1", a), SharedFixture.editor("B1", b)]
        let body = SharedFixture.body(members: [("A1", "editor", ra), ("B1", "editor", rb)])
        func item(_ n: Int) -> String {
            #"{"kind":"item","status":"recovered","id":"0123456789AB4DEF8123456789ABCDE\#(n)","vault_title":"架空\#(n)","vault_category":"webforms.WebForm","details":{}}"#
        }
        func vault(_ f: SharedFixture, _ body: Data) throws -> SharedVault { try SharedVault(f.file(body)) }

        // 第1世代は B。この Mac は第1世代を受け入れ、第2世代と第3世代を自分で（取り消しなしで）保存した。
        var base = SharedFixture()
        try base.append(signer: "B1", key: b, editors: editors, body: body)
        var mine2 = base
        try mine2.append(signer: "A1", key: a, editors: editors, body: body)
        var mine = mine2
        try mine.append(signer: "A1", key: a, editors: editors, body: body)
        let accepted = try vault(base, body).trustRecord(localKey: ka)
        let saved2 = try vault(mine2, body).savedTrustRecord(localKey: ka, previous: accepted, from: vault(base, body))
        let record = try vault(mine, body).savedTrustRecord(localKey: ka, previous: saved2, from: vault(mine2, body))
        require(record.lastOther?.generation == 1 && record.firstDigest == base.digests[0], "自分の署名でない最後の世代を記録する")
        require(record.alignBase?.generation == 1, "取り消しのない自分の保存では、合わせるときに残す世代を進めない")
        require(record.signerName == "架空のA1", "記録した世代の署名者の名前を記録する")
        require(try vault(mine, body).evaluate(record, localKey: ka) == .accept(update: nil), "同じ世代を開き直しても、残す世代を変えない")
        var fork = base
        let forkBody = SharedFixture.body(members: [("A1", "editor", ra), ("B1", "editor", rb)], items: [item(1)])
        try fork.append(signer: "A1", key: a, editors: editors, body: forkBody)
        require(try vault(fork, forkBody).canAlign(record, localKey: ka), "自分の署名だけを捨てるなら合わせる")
        require(!(try vault(fork, forkBody).canAlign(record, localKey: kb)), "記録したときと別の署名用の鍵では合わせない")
        require(!(try vault(fork, forkBody).canAlign(try vault(mine, body).trustRecord(localKey: ka), localKey: ka)),
                "受け入れた世代（第3世代）を捨てるときは合わせない")

        // 第2世代が B の記録から、A の第2世代に分かれたファイルには合わせない（B の第2世代を捨てる）。
        var withOther2 = base
        try withOther2.append(signer: "B1", key: b, editors: editors, body: body)
        var withOther = withOther2
        try withOther.append(signer: "A1", key: a, editors: editors, body: body)
        let otherRecord = try vault(withOther, body).savedTrustRecord(localKey: ka, previous: vault(withOther2, body).trustRecord(localKey: ka),
                                                                       from: vault(withOther2, body))
        require(otherRecord.lastOther?.generation == 2, "ほかの編集者の第2世代を記録する")
        require(!(try vault(fork, forkBody).canAlign(otherRecord, localKey: ka)), "ほかの編集者の世代を捨てるときは合わせない")

        // すべて自分の署名でも、第1世代が違うファイル（同じ保管庫 ID の無関係な履歴）には合わせない。
        var own1 = SharedFixture()
        try own1.append(signer: "A1", key: a, editors: editors, body: body)
        var own = own1
        try own.append(signer: "A1", key: a, editors: editors, body: body)
        let ownRecord = try vault(own, body).savedTrustRecord(localKey: ka, previous: vault(own1, body).trustRecord(localKey: ka), from: vault(own1, body))
        require(ownRecord.lastOther == nil, "すべて自分の署名なら、自分の署名でない世代はない")
        var unrelated = SharedFixture()
        let unrelatedBody = SharedFixture.body(members: [("A1", "editor", ra), ("B1", "editor", rb)], items: [item(2)])
        try unrelated.append(signer: "A1", key: a, editors: editors, body: unrelatedBody)
        require(!(try vault(unrelated, unrelatedBody).canAlign(ownRecord, localKey: ka)), "第1世代が違う履歴には合わせない")
        require(try vault(own1, body).canAlign(ownRecord, localKey: ka), "同じ第1世代から自分の世代だけを捨てるなら合わせる")

        // 第2段階までの記録（署名用の鍵を記録していない）と、合わせるときに残す世代のない記録（0.9.0 より前の記録）には合わせない。
        let old = SharedTrustRecord(generation: record.generation, digest: record.digest, editors: record.editors)
        require(!(try vault(fork, forkBody).canAlign(old, localKey: ka)), "署名用の鍵のない記録には合わせない")
        var noBase = record
        noBase.alignBase = nil
        require(!(try vault(fork, forkBody).canAlign(noBase, localKey: ka)), "合わせるときに残す世代のない記録には合わせない")
        require(try vault(mine, body).evaluate(noBase, localKey: ka) == .accept(update: try vault(mine, body).trustRecord(localKey: ka)),
                "古い記録を同じ世代で開くと、その世代を残す世代として記録する")
        var broken = record
        broken.lastOther = .init(generation: 0, digest: record.digest)
        require(!(try vault(fork, forkBody).canAlign(broken, localKey: ka)), "壊れた記録（第0世代）には合わせない")
        var brokenBase = record
        brokenBase.alignBase = .init(generation: 0, digest: record.digest)
        require(!(try vault(fork, forkBody).canAlign(brokenBase, localKey: ka)), "壊れた記録（残す世代が第0世代）には合わせない")

        // 記録の署名者は、記録した名前で表示する。開いたファイルの名簿で同じ ID の名前を変えても、記録の側は変わらない。
        let renamedBody = Data(String(decoding: forkBody, as: UTF8.self).replacingOccurrences(of: "架空のA1", with: "偽のA1").utf8)
        var renamed = base
        try renamed.append(signer: "A1", key: a, editors: editors, body: renamedBody)
        let pending = VaultSession.PendingTrust(vault: try vault(renamed, renamedBody), editing: nil, url: URL(fileURLWithPath: "/tmp/架空.age"),
                                                version: SHA256.hash(data: Data()), generation: 0, passphrase: Data(), replacing: record, reason: "")
        require(pending.comparison == "開いたファイル: 第2世代（署名: 偽のA1、このファイルの名簿による）\nこの Mac の記録: 第3世代（署名: 架空のA1）",
                "記録の署名者の名前を、開いたファイルの名簿で書き換えない: \(pending.comparison ?? "")")
        // 名簿の名前と ID に改行を入れたファイルは開かない（比べる表示に偽の行を作らせない）。
        for (from, to) in [("架空のA1", "偽\\nこの Mac の記録: 第9世代"), ("\"id\":\"B1\"", "\"id\":\"B1\\u202e\"")] {
            let badBody = Data(String(decoding: forkBody, as: UTF8.self).replacingOccurrences(of: from, with: to).utf8)
            var bad = base
            try bad.append(signer: "A1", key: a, editors: editors, body: badBody)
            require((try? vault(bad, badBody)) == nil, "名簿の名前や ID に改行や制御文字があるファイルは開かない: \(to)")
        }
        try checkSharedAlignRevocation()
        print("共有保管庫の記録を合わせてよいかの判定を確認しました。")
    }
}

extension SharedKey {
    /// 試験で、閲覧者の鍵で復号するための秘密鍵。
    func identityForTest(_ store: SharedKeyStore, _ pass: String) throws -> Data { try store.identity(of: self, passphrase: Data(pass.utf8)) }
}

extension RoundTrip {
    /// この Mac で権限を取り消して保存した世代を捨てる履歴には、照らし合わせずに合わせない（点検の指摘 F1）。
    static func checkSharedAlignRevocation() throws {
        let a = P256.Signing.PrivateKey(), e = P256.Signing.PrivateKey()
        let ka = a.publicKey.x963Representation.base64EncodedString()
        let ra = "age1" + String(repeating: "q", count: 58), re = "age1" + String(repeating: "p", count: 58)
        let r1 = "age1" + String(repeating: "z", count: 58), r2 = "age1" + String(repeating: "y", count: 58)
        func vault(_ f: SharedFixture, _ body: Data) throws -> SharedVault { try SharedVault(f.file(body)) }
        func save(_ f: inout SharedFixture, _ editors: [String], _ body: Data, after record: SharedTrustRecord, from before: SharedVault) throws -> SharedTrustRecord {
            try f.append(signer: "A1", key: a, editors: editors, body: body)
            return try vault(f, body).savedTrustRecord(localKey: ka, previous: record, from: before)
        }
        let onlyA = [SharedFixture.editor("A1", a)]

        // 編集者が A だけ。第2世代で閲覧者 R1 を外す。外された R1 が第1世代のファイルに戻しても合わせない。
        let body1 = SharedFixture.body(members: [("A1", "editor", ra), ("R1", "viewer", r1), ("R2", "viewer", r2)])
        var f = SharedFixture()
        try f.append(signer: "A1", key: a, editors: onlyA, body: body1)
        let first = f
        let created = try vault(f, body1).trustRecord(localKey: ka)
        let body2 = SharedFixture.body(members: [("A1", "editor", ra), ("R2", "viewer", r2)])
        let removed1 = try save(&f, onlyA, body2, after: created, from: vault(first, body1))
        require(removed1.alignBase?.generation == 2, "閲覧者を外した世代を、合わせるときに残す世代にする")
        require(!(try vault(first, body1).canAlign(removed1, localKey: ka)), "閲覧者を外した世代を捨てる巻き戻しには合わせない")
        var same = first
        let sameRecord = try save(&same, onlyA, body1, after: created, from: vault(first, body1))
        require(try vault(first, body1).canAlign(sameRecord, localKey: ka), "取り消しのない自分の世代だけを捨てるなら合わせる")

        // 続けて第3世代で R2 も外す。第2世代（1回目の取り消しだけ）に戻しても合わせない。
        let second = f
        let body3 = SharedFixture.body(members: [("A1", "editor", ra)])
        let removed2 = try save(&f, onlyA, body3, after: removed1, from: vault(second, body2))
        require(try removed2.alignBase?.generation == 3 && !(try vault(second, body2).canAlign(removed2, localKey: ka)),
                "2回目の取り消しを捨てる履歴には合わせない")
        // 取り消しのあとの、項目だけの保存を捨てるなら合わせる。
        let third = f
        let item = #"{"kind":"item","status":"recovered","id":"0123456789AB4DEF8123456789ABCDE1","vault_title":"架空","vault_category":"webforms.WebForm","details":{}}"#
        let body4 = SharedFixture.body(members: [("A1", "editor", ra)], items: [item])
        let edited = try save(&f, onlyA, body4, after: removed2, from: vault(third, body3))
        require(try edited.alignBase?.generation == 3 && (try vault(third, body3).canAlign(edited, localKey: ka)),
                "取り消した世代が残っていれば、そのあとの自分の保存を捨てて合わせる")

        // 復号用の鍵の入れ替えも取り消しとして扱う。
        var rekey = first
        let rekeyed = try save(&rekey, onlyA, SharedFixture.body(members: [("A1", "editor", ra), ("R1", "viewer", "age1" + String(repeating: "x", count: 58)), ("R2", "viewer", r2)]),
                               after: created, from: vault(first, body1))
        require(!(try vault(first, body1).canAlign(rekeyed, localKey: ka)), "復号用の鍵を入れ替えた世代を捨てる巻き戻しには合わせない")

        // 編集者が A と E。第2世代で A が E を閲覧者にする。E が第1世代から分かれた履歴を作っても合わせない。
        let both = [SharedFixture.editor("A1", a), SharedFixture.editor("E1", e)]
        let bodyAE = SharedFixture.body(members: [("A1", "editor", ra), ("E1", "editor", re)])
        var g = SharedFixture()
        try g.append(signer: "A1", key: a, editors: both, body: bodyAE)
        let start = g
        let startRecord = try vault(g, bodyAE).trustRecord(localKey: ka)
        let demoted = try save(&g, onlyA, SharedFixture.body(members: [("A1", "editor", ra), ("E1", "viewer", re)]), after: startRecord, from: vault(start, bodyAE))
        require(demoted.alignBase?.generation == 2, "編集者を閲覧者にした世代を、合わせるときに残す世代にする")
        for extra in [1, 2] {
            var forked = start
            for _ in 0..<extra { try forked.append(signer: "E1", key: e, editors: both, body: bodyAE) }
            require(!(try vault(forked, bodyAE).canAlign(demoted, localKey: ka)), "外された編集者が分けた履歴には合わせない（\(extra)世代）")
        }

        // 保存のあとに記録を進められず、自分の取り消しの世代を開き直して受け入れたときも、その世代を残す世代にする。
        guard case .accept(let update?) = try vault(second, body2).evaluate(created, localKey: ka) else { fatalError("続きの世代を受け入れなかった") }
        require(try update.alignBase?.generation == 2 && !(try vault(first, body1).canAlign(update, localKey: ka)),
                "受け入れた世代を捨てる巻き戻しには合わせない")
        print("権限を取り消した世代を捨てる履歴に合わせないことを確認しました。")
    }
}
