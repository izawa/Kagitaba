import Foundation
import CryptoKit

extension RoundTrip {
    // 共有保管庫を鍵の Touch ID の登録で開くこと、編集者が Touch ID で編集に戻ること、個人用の保管庫からの取り込みを、Session から確かめる。
    @MainActor
    static func checkSharedFifth(in root: URL) async throws {
        let pass = "第5段階の架空の合言葉"
        let aKeys = SharedKeyStore(root: root.appendingPathComponent("担当者の Mac", isDirectory: true))
        let ka = try aKeys.create(.x25519, passphrase: Data(pass.utf8)).0
        let other = try aKeys.create(.x25519, passphrase: Data(pass.utf8)).0   // 同じパスフレーズの、名簿にない鍵
        let a = P256.Signing.PrivateKey()
        let signing = knownSigning(a)
        _ = try signing.create(ka)
        let body = SharedFixture.body(members: [("A1", "editor", ka.recipient)])
        var fixture = SharedFixture()
        try fixture.append(signer: "A1", key: a, editors: [SharedFixture.editor("A1", a)], body: body)
        let folder = root.appendingPathComponent("第5段階の共有フォルダ", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = folder.appendingPathComponent("勉強会.age")
        try VaultCodec.transform(7, fixture.file(body), Data(ka.recipient.utf8)).write(to: file)

        func settle(_ session: VaultSession) async throws { while session.busy { try await Task.sleep(for: .milliseconds(20)) } }
        let enrollments = FakeEnrollments(), biometrics = FakeBiometrics()
        var clock = Date(timeIntervalSince1970: 2_000_000_000)
        let s = VaultSession(biometrics: biometrics.gate, enrollments: enrollments.gate, now: { clock },
                             sharedKeys: aKeys, sharedTrust: .memory(), sharedSigning: signing)

        // 保管庫のパスの登録（同じ場所に以前あった個人用の保管庫のもの）では、共有用の保管庫を開かない。Chrome の要求でも開かない。
        enrollments.records[EnrollmentTarget.personal(file).account] = EnrolledPassphrase(passphrase: Data(pass.utf8), enteredAt: clock)
        enrollments.records[EnrollmentTarget.sharedKey(ka).account] = EnrolledPassphrase(passphrase: Data(pass.utf8), enteredAt: clock)
        let browser = VaultSession(biometrics: biometrics.gate, enrollments: enrollments.gate, now: { clock },
                                   sharedKeys: aKeys, sharedTrust: .memory(), sharedSigning: signing)
        require(browser.openForBrowser(file) == nil && enrollments.attempts.isEmpty, "Chrome の要求では共有用の保管庫を開かない")
        enrollments.records[EnrollmentTarget.sharedKey(ka).account] = nil
        s.selectFile(file)
        require(s.selectedShared && !s.canUnlockWithBiometrics && s.unlockWithBiometrics() == nil, "パスの登録では共有用の保管庫を開かない")

        // 鍵の登録があれば、その鍵だけで開く。期限は鍵の登録の日時で判定する。
        enrollments.records[EnrollmentTarget.sharedKey(ka).account] = EnrolledPassphrase(passphrase: Data(pass.utf8), enteredAt: clock)
        clock += Enrollments.passphraseInterval
        s.refreshUnlockOptions()
        require(!s.canUnlockWithBiometrics, "期限を過ぎた鍵の登録では開かない")
        clock -= 60
        s.refreshUnlockOptions()
        require(s.canUnlockWithBiometrics && s.sharedUnlockKeys == [ka], "期限内の鍵の登録で開ける")
        try await enrollments.answer(0, .verified(()), completion: s.unlockWithBiometrics())
        try await settle(s)
        require(enrollments.attempts[0].target == .sharedKey(ka) && s.pendingTrust != nil, "鍵の登録で開いても、初めて開く保管庫は照らし合わせを待つ")
        s.acceptTrust()
        require(s.canModify && s.shared?.editable == true, "Touch ID で開いても編集者になる: \(s.message ?? "")")
        s.message = nil

        // 未保存の編集を残して画面をロックすると、Touch ID で戻れる。
        s.startEdit(new: .login)
        s.draft?.title = "戻る前の項目"
        try s.apply(s.draft!)
        s.requestAutoLock()
        require(s.screenLocked && s.canResumeWithBiometrics, "編集者は Touch ID で編集に戻れる")
        let resuming = s.resumeWithBiometrics()
        try await biometrics.answer(biometrics.attempts.count - 1, .verified(()), completion: resuming)
        require(!s.screenLocked && s.dirty, "Touch ID で戻り、未保存の編集が残る")
        s.save(asCopy: false)
        try await settle(s)
        require(!s.dirty && s.shared?.generation == 2, "保存する: \(s.message ?? "")")

        // 名簿にない鍵の登録を選んでも、ほかの鍵は試さない。
        enrollments.records[EnrollmentTarget.sharedKey(other).account] = EnrolledPassphrase(passphrase: Data(pass.utf8), enteredAt: clock)
        s.lock()
        require(Set(s.sharedUnlockKeys) == [ka, other] && s.unlockWithBiometrics() == nil, "登録した鍵が複数なら、鍵を選ばずには開かない")
        try await enrollments.answer(1, .verified(()), completion: s.unlockWithBiometrics(key: other))
        try await settle(s)
        require(s.document == nil && s.message == VaultSession.sharedEnrollmentUnusable, "選んだ鍵だけを試す: \(s.message ?? "")")
        s.message = nil

        try await checkPersonalImportSession(s, root: root, pass: pass, enrollments: enrollments, settle: settle)
        print("共有保管庫の Touch ID と個人用の保管庫からの取り込みを確かめた")
    }

    @MainActor
    private static func checkPersonalImportSession(_ s: VaultSession, root: URL, pass: String, enrollments: FakeEnrollments,
                                                   settle: (VaultSession) async throws -> Void) async throws {
        s.unlock(pass)
        try await settle(s)
        require(s.canChangeShared, "パスフレーズで開き直す: \(s.message ?? "")")

        // 個人用の保管庫を作る。
        let personalPass = "個人用の架空の合言葉"
        var personal = try VaultDocument.empty()
        let row = try personal.add(.login)
        try personal.change(row, .init(title: "個人の項目"))
        let personalFile = root.appendingPathComponent("個人用.age")
        try VaultCodec.transform(2, personal.serialized(), Data(personalPass.utf8)).write(to: personalFile)
        let writes = enrollments.writes
        let personalBytes = try Data(contentsOf: personalFile)

        // 共有用の保管庫そのものと、誤ったパスフレーズは受け付けない。
        s.beginSharedOperation(.personal)
        s.selectPersonalImport(s.url!)
        s.loadPersonalImport(pass)
        require(s.importProblem == SharedVaultError.sameVault.errorDescription && s.personalSource == nil, "開いている保管庫は取り込まない")
        s.selectPersonalImport(personalFile)
        s.loadPersonalImport("違う合言葉")
        try await settle(s)
        require(s.personalSource == nil && s.importProblem != nil, "誤ったパスフレーズでは開かない")

        // ロックすると、取り込み元を捨てる。
        s.loadPersonalImport(personalPass)
        try await settle(s)
        require(s.personalSource?.document.entries.first?.title == "個人の項目" && s.readiness == .busy, "個人用の保管庫を開く")
        s.lock()
        require(s.personalSource == nil && s.personalImportURL == nil && s.sharedOperation == nil, "ロックで取り込み元を捨てる")
        s.unlock(pass)
        try await settle(s)

        s.beginSharedOperation(.personal)
        s.selectPersonalImport(personalFile)
        s.loadPersonalImport(personalPass)
        try await settle(s)
        guard let source = s.personalSource else { fatalError("個人用の保管庫を開けない: \(s.importProblem ?? "")") }
        let generation = s.shared?.generation ?? 0
        s.importFromPersonal([ImportSelection(itemRow: source.document.entries[0].id, attachmentRows: [])])
        try await settle(s)
        try await settle(s)
        require(s.shared?.generation == generation + 1 && s.document?.entries.contains { $0.title == "個人の項目" } == true
                && s.sharedOperation == nil && !s.dirty, "取り込んで新しい世代を保存する: \(s.message ?? "")")
        require(try enrollments.writes == writes && Data(contentsOf: personalFile) == personalBytes,
                "取り込み元の保管庫と Touch ID の登録は変えない")
    }
}
