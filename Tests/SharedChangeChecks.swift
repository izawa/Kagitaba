import Foundation
import CryptoKit

extension RoundTrip {
    // 編集者が名簿を変え、自分の署名用の鍵を入れ替え、バックアップから項目を取り込む。Session からの流れを確かめる。
    @MainActor
    static func checkSharedChange(in root: URL) async throws {
        let pass = "名簿を変える架空の合言葉"
        func keys(_ name: String) -> SharedKeyStore { SharedKeyStore(root: root.appendingPathComponent(name, isDirectory: true)) }
        let aKeys = keys("担当者の Mac"), bKeys = keys("副担当の Mac"), cKeys = keys("閲覧者の Mac"), newKeys = keys("担当者の新しい Mac")
        let ka = try aKeys.create(.x25519, passphrase: Data(pass.utf8)).0
        let kb = try bKeys.create(.x25519, passphrase: Data(pass.utf8)).0
        let kc = try cKeys.create(.x25519, passphrase: Data(pass.utf8)).0
        // 担当者の新しい Mac には、復号用の鍵の控えを移す。
        let copy = root.appendingPathComponent("担当者の鍵の控え.age")
        try aKeys.exportCopy(of: ka, to: copy, passphrase: Data(pass.utf8))
        _ = try newKeys.importFile(VaultFile.read(copy), passphrase: Data(pass.utf8))
        let a = P256.Signing.PrivateKey(), b = P256.Signing.PrivateKey(), a2 = P256.Signing.PrivateKey()
        let signingA = knownSigning(a), signingB = knownSigning(b), signingA2 = knownSigning(a2)
        _ = try signingA.create(ka)
        _ = try signingB.create(kb)
        _ = try signingA2.create(ka)

        // 第1世代: A が編集者、C が閲覧者。項目を1つ置く。
        let item = #"{"kind":"item","status":"recovered","id":"0123456789AB4DEF8123456789ABCDEF","vault_title":"勉強会のSNS","vault_category":"webforms.WebForm","details":{"note":12345678901234567890}}"#
        let body = SharedFixture.body(members: [("A1", "editor", ka.recipient), ("C1", "viewer", kc.recipient)], items: [item])
        var fixture = SharedFixture()
        try fixture.append(signer: "A1", key: a, editors: [SharedFixture.editor("A1", a)], body: body)
        let folder = root.appendingPathComponent("名簿の共有フォルダ", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = folder.appendingPathComponent("勉強会.age")
        try VaultCodec.transform(7, fixture.file(body), Data("\(ka.recipient)\n\(kc.recipient)".utf8)).write(to: file)

        func settle(_ session: VaultSession) async throws { while session.busy { try await Task.sleep(for: .milliseconds(20)) } }
        func open(_ keys: SharedKeyStore, _ signing: SharedSigningStore, trust: SharedTrustStore = .memory()) async throws -> VaultSession {
            let session = VaultSession(sharedKeys: keys, sharedTrust: trust, sharedSigning: signing)
            session.selectFile(file)
            session.unlock(pass)
            try await settle(session)
            session.acceptTrust()
            return session
        }
        let trustA = SharedTrustStore.memory()
        let s = try await open(aKeys, signingA, trust: trustA)
        require(s.canModify && s.canChangeShared, "編集者は名簿を変えられる: \(s.canModify) \(s.dirty) \(s.busy) \(s.screenLocked) \(s.sheetOpen) \(s.sharedOperation == nil) \(s.message ?? "")")

        // 未保存の編集があるあいだは始められない。
        s.selection = s.document?.entries.first?.id
        s.setDeleted(true)
        require(!s.canChangeShared, "未保存の編集があれば名簿を変えない")
        s.save(asCopy: false)
        try await settle(s)
        require(!s.dirty && s.canChangeShared, "保存すると名簿を変えられる: \(s.message ?? "")")
        s.message = nil

        // B を編集者として足し、C を外す。確定すると、すぐ第3世代として保存する。
        s.beginSharedOperation(.members)
        var roster = try require(s.rosterForEditing(), "名簿を編集用の形にする")
        let invitation = try SharedMemberInvitation.parse(kb.memberString(name: "架空の副担当", email: "b@example.org",
                                                                          signingKey: b.publicKey.x963Representation))
        let bID = roster.add(name: invitation.name!, email: invitation.email!, recipient: invitation.recipient, signingKey: invitation.signingKey)
        roster.remove(id: "C1")
        require(s.commitRoster(roster) == nil, "名簿の変更を確かめる")
        try await settle(s)
        require(s.shared?.generation == 3 && s.sharedOperation == nil && s.shared?.members.map(\.id) == ["A1", bID]
                && s.shared?.editors.count == 2 && s.message?.contains("第3世代") == true, "名簿を変えた世代を保存する: \(s.message ?? "")")
        require(try trustA.load(fixture.vaultID)?.alignBase?.generation == 3, "メンバーを外した世代を、合わせるときに残す世代として記録する")

        // B は編集者として開ける。外した C は開けない。
        let sb = try await open(bKeys, signingB)
        require(sb.canModify && sb.shared?.generation == 3, "足した編集者が編集者として開く")
        let sc = VaultSession(sharedKeys: cKeys, sharedTrust: .memory(), sharedSigning: .memory())
        sc.selectFile(file)
        sc.unlock(pass)
        try await settle(sc)
        require(sc.document == nil && sc.pendingTrust == nil && sc.message != nil, "外したメンバーは新しい世代を開けない")

        // 取り込みのシートからは、名簿を確定できない。
        s.beginSharedOperation(.backups)
        require(s.commitRoster(roster) == nil && !s.busy && s.shared?.generation == 3, "取り込みのシートで名簿を保存しない")
        s.endSharedOperation()

        // 自分を外すことはできない。シートは閉じない。
        s.beginSharedOperation(.members)
        var invalid = try require(s.rosterForEditing(), "名簿を編集用の形にする")
        invalid.remove(id: "A1")
        require(s.commitRoster(invalid) == SharedVaultError.signerChanged.errorDescription && s.sharedOperation == .members && !s.busy,
                "自分を名簿から外さない")
        s.requestAutoLock()
        require(s.sharedOperation == nil, "自動ロックで名簿の変更をやめる")
        require(s.commitRoster(roster) == nil && !s.busy, "ロックのあとの確定は受け付けない")
        if s.screenLocked { s.resume(pass) }
        if s.document == nil {
            s.unlock(pass)
            try await settle(s)
        }

        // A が自分の署名用の鍵を、新しい Mac の鍵に入れ替える。古い Mac は閲覧のみに切り替わる。
        s.beginSharedOperation(.members)
        var rotate = try require(s.rosterForEditing(), "名簿を編集用の形にする")
        rotate.setSigningKey(id: "A1", a2.publicKey.x963Representation)
        require(s.commitRoster(rotate) == nil, "自分の署名用の鍵を入れ替える")
        try await settle(s)
        require(s.shared?.generation == 4 && !s.canModify && s.shared?.editable == false, "古い Mac は閲覧のみになる: \(s.message ?? "")")
        require(s.message?.contains(s.shared?.confirmation ?? "-") == true && s.message?.contains("名簿から外れた") == true,
                "確認用の文字列と、閲覧のみになった理由を出す: \(s.message ?? "")")
        require(try trustA.load(fixture.vaultID)?.localKey == nil, "古い Mac の記録に署名用の鍵を残さない")
        require(try trustA.load(fixture.vaultID)?.alignBase?.generation == 4, "署名用の鍵を入れ替えた世代を、合わせるときに残す世代として記録する")
        let renewed = try await open(newKeys, signingA2)
        require(renewed.canModify && renewed.shared?.generation == 4, "新しい Mac が編集者として開く")

        // 新しい Mac で、バックアップから第1世代の項目を取り込む。古い Mac のバックアップの第1世代を新しい Mac にも置く。
        let oldStorage = SharedVaultStorage(root: aKeys.root, vaultID: fixture.vaultID)
        let newStorage = SharedVaultStorage(root: newKeys.root, vaultID: fixture.vaultID)
        try newStorage.prepare()
        let oldest = try require(oldStorage.listBackups().last, "古い Mac にバックアップがある")
        try FileManager.default.copyItem(at: oldStorage.backups.appendingPathComponent(oldest), to: newStorage.backups.appendingPathComponent(oldest))
        renewed.beginSharedOperation(.backups)
        require(renewed.sharedBackupNames() == [oldest], "バックアップの一覧を出す")
        renewed.loadBackup(oldest)
        try await settle(renewed)
        let source = try require(renewed.backupSource, "バックアップを取り込み元にする: \(renewed.message ?? "")")
        require(source.latest.generation == 1 && renewed.document?.entries.first?.deleted == true, "第1世代では項目がゴミ箱にない")
        renewed.importFromBackup([ImportSelection(itemRow: source.document.entries[0].id, attachmentRows: [])])
        try await settle(renewed)
        try await settle(renewed)
        let entries = renewed.document?.entries ?? []
        require(renewed.shared?.generation == 5 && entries.count == 2 && entries.filter { !$0.deleted }.map(\.title) == ["勉強会のSNS"]
                && Set(entries.map(\.uuid)).count == 2, "取り込んだ項目を新しい ID で足して保存する: \(renewed.message ?? "")")
        let saved = try SharedVault(VaultCodec.transform(8, VaultFile.read(file), newKeys.identity(of: ka, passphrase: Data(pass.utf8))))
        require(String(decoding: try saved.document.sharedContent(), as: UTF8.self).contains("12345678901234567890"), "数値の精度を保つ")
        // 名前が長すぎるときは、共有保管庫を作らない（あとから名簿を変えられなくなるため）。
        let creator = VaultSession(sharedKeys: aKeys, sharedTrust: .memory(), sharedSigning: signingA)
        creator.beginCreateShared()
        creator.createSharedVault(key: ka, passphrase: pass, name: String(repeating: "長", count: 129), email: "")
        require(creator.url == nil && creator.message == SharedKeyError.name.errorDescription, "長すぎる名前では作らない: \(creator.message ?? "")")
        print("共有保管庫の名簿の変更、署名用の鍵の入れ替え、バックアップからの取り込みを確認しました。")
    }

    /// 値がなければ止める。
    static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { fatalError(message) }
        return value
    }
}
