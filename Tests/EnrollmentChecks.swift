import CryptoKit
import Foundation
import Security

/// 試験で Touch ID の登録を差し替える。登録はメモリに置き、照合の結果は試験が返すまで試行ごとに保留する。
@MainActor
final class FakeEnrollments {
    final class Attempt {
        let target: EnrollmentTarget
        var cancelled = false
        var continuation: CheckedContinuation<BiometricOutcome<EnrolledPassphrase>, Never>?
        init(_ target: EnrollmentTarget) { self.target = target }
    }

    var records: [String: EnrolledPassphrase] = [:]
    /// 登録を書き込んだ回数。
    private(set) var writes = 0
    /// true のあいだ、登録の削除に失敗する。
    var failRemoval = false
    var failReading = false
    private(set) var attempts: [Attempt] = []

    struct RemovalFailed: Error {}

    var gate: Enrollments {
        Enrollments(
            enteredAt: { target in
                if self.failReading { throw EnrollmentError.corrupt }
                return self.records[target.account]?.enteredAt
            },
            enroll: { target, passphrase, enteredAt in
                self.writes += 1
                self.records[target.account] = EnrolledPassphrase(passphrase: passphrase, enteredAt: enteredAt)
            },
            remove: { target in
                if self.failRemoval { throw RemovalFailed() }
                self.records[target.account] = nil
            },
            begin: { target, _ in
                let attempt = Attempt(target)
                self.attempts.append(attempt)
                let result = Task { @MainActor in await withCheckedContinuation { attempt.continuation = $0 } }
                return BiometricAttempt(result: result, cancel: { attempt.cancelled = true })
            })
    }

    /// 試行 index に結果を返し、Session がその完了を処理し終えるまで待つ。verified なら登録の中身を返す。
    func answer(_ index: Int, _ outcome: BiometricOutcome<Void>, completion: Task<Void, Never>?) async throws {
        guard index < attempts.count else { fatalError("試行 \(index) が始まっていない（\(attempts.count) 件）") }
        let attempt = attempts[index]
        for _ in 0..<200 where attempt.continuation == nil { try await Task.sleep(for: .milliseconds(5)) }
        switch outcome {
        case .verified: attempt.continuation!.resume(returning: .verified(records[attempt.target.account]!))
        case .cancelled: attempt.continuation!.resume(returning: .cancelled)
        case .failed(let reason): attempt.continuation!.resume(returning: .failed(reason))
        }
        attempt.continuation = nil
        await completion?.value
    }
}

extension RoundTrip {
    /// 包む処理を、SE ではない P-256 鍵で往復させる。期限の日時や登録先を書き換えると取り出せない。
    static func checkEnrollmentCrypto() throws {
        let file = URL(fileURLWithPath: "/架空/一時/../保管庫.age")
        require(EnrollmentTarget.personal(file).account.utf8.elementsEqual("/架空/保管庫.age".utf8), "個人用の登録先は従来と同じパスを使う")
        let key = P256.KeyAgreement.PrivateKey()
        let enteredAt = Date(timeIntervalSince1970: 1_800_000_000.25)
        let passphrase = Data("架空の合言葉".utf8)
        let sealed = try EnrollmentStore.seal(passphrase, to: key.publicKey, keyData: Data(), account: "/架空/保管庫.age", enteredAt: enteredAt)
        // キーチェーンに置くときと同じく、plist に書いて読み戻してから取り出す（日時の表現が追加認証データと合うこと）。
        let record = try PropertyListDecoder().decode(EnrollmentRecord.self, from: PropertyListEncoder().encode(sealed))
        let agree = { (peer: P256.KeyAgreement.PublicKey) in try key.sharedSecretFromKeyAgreement(with: peer) }
        require(try EnrollmentStore.open(record, account: "/架空/保管庫.age", agree: agree) == passphrase, "包んだパスフレーズの往復")
        let again = try EnrollmentStore.seal(passphrase, to: key.publicKey, keyData: Data(), account: "/架空/保管庫.age", enteredAt: enteredAt)
        require(again.ephemeral != record.ephemeral && again.sealed != record.sealed, "包むたびに一時鍵を作り直す")
        var moved = record
        moved.passphraseEnteredAt = enteredAt.addingTimeInterval(7 * 24 * 60 * 60)
        do { _ = try EnrollmentStore.open(moved, account: "/架空/保管庫.age", agree: agree); fatalError("期限の日時を書き換えても取り出せた") } catch {}
        do { _ = try EnrollmentStore.open(record, account: "/架空/別の保管庫.age", agree: agree); fatalError("別の登録先で取り出せた") } catch {}
        do { _ = try EnrollmentStore.open(record, account: "/架空/保管庫.age") { try P256.KeyAgreement.PrivateKey().sharedSecretFromKeyAgreement(with: $0) }; fatalError("別の鍵で取り出せた") } catch {}

        // 鍵の操作での取り消しは、包まれたエラーでも取り消しとして扱う。
        require(TouchID.isCancellation(NSError(domain: "CryptoTokenKit", code: -4)) &&
                TouchID.isCancellation(NSError(domain: "架空", code: 1, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSOSStatusErrorDomain, code: Int(errSecUserCanceled))])) &&
                !TouchID.isCancellation(NSError(domain: "CryptoTokenKit", code: -3)), "取り消しの見分け")

        let now = Date()
        let interval = Enrollments.passphraseInterval
        require(Enrollments.isFresh(now, now: now) && Enrollments.isFresh(now.addingTimeInterval(-interval + 1), now: now), "期限内")
        require(!Enrollments.isFresh(now.addingTimeInterval(-interval), now: now), "ちょうど期限の時刻は期限切れ")
        require(!Enrollments.isFresh(now.addingTimeInterval(60), now: now), "未来の日時（時計が戻った）は期限切れ")
    }

    /// 鍵のファイルは試験用のフォルダに置き、Touch ID の登録はメモリにだけ書く。
    @MainActor
    static func checkSharedKeyEnrollment(in root: URL) async throws {
        let store = SharedKeyStore(root: root.appendingPathComponent("共有の鍵の登録", isDirectory: true))
        let password = "鍵を守る架空の合言葉"
        let secret = Data(password.utf8)
        let key = try store.create(.x25519, passphrase: secret).0
        let other = try store.create(.x25519, passphrase: secret).0
        let file = store.fileURL(for: key)
        let account = "shared-key:" + key.fingerprint
        require(EnrollmentTarget.sharedKey(key).account == account && key.fingerprint.count == 64, "共有用の登録先には fingerprint の全桁を使う")

        let fake = FakeEnrollments()
        let biometrics = FakeBiometrics()
        let personal = Data("個人用の合言葉".utf8)
        try fake.gate.enroll(.personal(file), personal, Date())
        let model = SharedKeysModel(store: store, signing: .memory(), enrollments: fake.gate, biometrics: biometrics.gate)
        func submit(_ password: String) {
            model.passphrasePrompt = PassphrasePrompt(action: .enroll(key))
            model.submit(password)
            require(model.passphrasePrompt == nil, "入力が済んだらシートを閉じる")
        }
        func settle() async throws {
            while model.busy { try await Task.sleep(for: .milliseconds(10)) }
        }

        require(model.enrollmentStatus[key] == .unregistered, "個人用の登録は共有用に使わない")
        let writes = fake.writes
        submit("誤った合言葉")
        try await settle()
        require(fake.writes == writes && model.message != nil, "誤ったパスフレーズでは登録しない")

        // 同じパスフレーズで開けても、ファイル名と中身の公開鍵が違えば登録しない。
        let original = try VaultFile.read(file)
        try VaultFile.read(store.fileURL(for: other)).write(to: file)
        submit(password)
        try await settle()
        require(fake.writes == writes, "別の鍵では登録しない")
        try original.write(to: file)
        submit(password)
        model.cancelInput()
        try await settle()
        require(fake.writes == writes, "鍵の確認中にロックしたら登録しない")

        let before = Date()
        submit(password)
        let submitted = Date()
        try await settle()
        guard let record = fake.records[account] else { fatalError("共有用の登録がない") }
        require(record.passphrase == secret && (before...submitted).contains(record.enteredAt), "入力した時刻で鍵のパスフレーズを登録する")
        let expiresAt = record.enteredAt.addingTimeInterval(Enrollments.passphraseInterval)
        require(model.enrollmentStatus[key] == .registered(expiresAt: expiresAt) && model.enrollmentStatus[other] == .unregistered,
                "選んだ鍵だけに期限を表示する")

        fake.records[account] = EnrolledPassphrase(passphrase: secret, enteredAt: Date().addingTimeInterval(-Enrollments.passphraseInterval))
        model.refresh()
        require(model.enrollmentStatus[key] == .expired, "2週間経った登録は期限切れになる")
        fake.failReading = true
        model.refresh()
        require(model.enrollmentStatus[key] == .unreadable, "読めない登録は未登録と区別する")
        biometrics.available = false
        submit(password)
        try await settle()
        require(!model.touchIDAvailable && fake.writes == writes + 1, "Touch ID を使えないときは登録できない")
        model.removeEnrollment(key)
        require(fake.records[account] == nil && fake.records[file.path]?.passphrase == personal,
                "Touch ID を使えなくても、読めない共有用の登録だけを解除できる")
    }

    /// ロックした保管庫を Touch ID で開く。登録、期限、外で変わったパスフレーズ、照合中と復号中のロック、別の場所への作成、
    /// パスフレーズを入力したときに登録を黙って包み直さず、更新するかたずねることを確かめる。
    @MainActor
    static func checkBiometricUnlock(in root: URL, original: Data, password: String) async throws {
        let biometrics = FakeBiometrics()
        let fake = FakeEnrollments()
        // 期限を越えさせる場面でだけ時刻を固定する。それ以外は今の時刻。
        var clock: Date?
        // 登録を更新するかの問いへの答えと、たずねた理由。during は、たずねているあいだに起きることを差し込む。
        var accept = false
        var asked: [EnrollmentUpdate] = []
        var during: (() -> Void)?
        let session = VaultSession(biometrics: biometrics.gate, enrollments: fake.gate,
                                   askEnrollmentUpdate: { reason, _ in asked.append(reason); during?(); during = nil; return accept },
                                   now: { clock ?? Date() })
        func settle() async throws { while session.busy { try await Task.sleep(for: .milliseconds(10)) } }
        let file = root.appendingPathComponent("指紋で開く試験.age")
        try VaultFile.write(original, to: file, expected: nil)
        let secret = Data(password.utf8)

        // パスフレーズで開いてから登録する。期限の起点は、パスフレーズを入力して確かめた時刻。
        session.selectFile(file)
        require(session.enrollmentState == .none && !session.canUnlockWithBiometrics, "未登録")
        session.unlock(password)
        try await settle()
        require(session.canToggleTouchIDUnlock && !session.touchIDUnlockEnabled, "登録できる")
        session.setTouchIDUnlock(true)
        guard let enrolled = fake.records[file.path] else { fatalError("登録") }
        require(enrolled.passphrase == secret && abs(enrolled.enteredAt.timeIntervalSinceNow) < 60 && session.touchIDUnlockEnabled, "登録の中身")

        // ロックしたら Touch ID で開ける。開いても期限の起点は変えない。
        session.lock()
        require(session.enrollmentState == .ready && session.canUnlockWithBiometrics, "ロックしたら Touch ID で開ける")
        let first = session.unlockWithBiometrics()
        require(session.verifyingBiometrics && session.unlockWithBiometrics() == nil, "照合を二重に始めた")
        session.unlock(password)
        require(session.document == nil, "照合中にパスフレーズで開いた")
        try await fake.answer(0, .verified(()), completion: first)
        try await settle()
        require(session.document != nil && fake.records[file.path]!.enteredAt == enrolled.enteredAt, "Touch ID で開いても期限を延ばさない")

        // Touch ID で開いたあとに登録し直しても、期限の起点は最後にパスフレーズを入力した時刻のまま。
        let earlier = Date().addingTimeInterval(-13 * 24 * 60 * 60)
        fake.records[file.path] = EnrolledPassphrase(passphrase: secret, enteredAt: earlier)
        session.lock()
        try await fake.answer(1, .verified(()), completion: session.unlockWithBiometrics())
        try await settle()
        session.setTouchIDUnlock(false)
        require(fake.records[file.path] == nil && !session.touchIDUnlockEnabled, "登録を消す")
        session.setTouchIDUnlock(true)
        require(fake.records[file.path]?.enteredAt == earlier, "登録し直しで期限を延ばした")

        // 期限内の登録があっても、パスフレーズで開いただけでは包み直さず、たずねもしない（足された指紋を黙って認めない）。
        // 利用者が有効にしていない、ほかのプロセスが置いた登録でも同じ。
        let fresh = EnrolledPassphrase(passphrase: Data("置かれた架空の合言葉".utf8), enteredAt: Date().addingTimeInterval(-60))
        fake.records[file.path] = fresh
        session.lock()
        let writes = fake.writes
        session.unlock(password)
        try await settle()
        require(session.document != nil && fake.writes == writes && asked.isEmpty && fake.records[file.path]?.passphrase == fresh.passphrase, "期限内の登録を黙って包み直した")
        session.selectFirstItem()
        session.startEdit()
        session.draft!.title = "登録の試験の編集"
        try session.apply(session.draft!)
        session.requestAutoLock()
        session.resume(password)
        require(!session.screenLocked && fake.writes == writes && asked.isEmpty, "隠したあとのパスフレーズで包み直した")
        session.message = nil

        // 期限が過ぎたら Touch ID では開かない。パスフレーズで開くと更新するかたずね、断れば何も書かない。
        let old = EnrolledPassphrase(passphrase: secret, enteredAt: Date().addingTimeInterval(-15 * 24 * 60 * 60))
        fake.records[file.path] = old
        session.lock()
        require(session.enrollmentState == .expired && !session.canUnlockWithBiometrics && session.unlockWithBiometrics() == nil, "期限切れ")
        session.unlock(password)
        try await settle()
        require(asked == [.expired] && fake.writes == writes && session.enrollmentState == .expired, "断ったら更新しない")
        // 受け入れれば包み直して期限が戻る。
        session.lock()
        accept = true
        session.unlock(password)
        try await settle()
        require(asked == [.expired, .expired] && session.enrollmentState == .ready && abs(fake.records[file.path]!.enteredAt.timeIntervalSinceNow) < 60, "受け入れて期限を戻す")
        // たずねているあいだにロックされたら、受け入れても書かない。
        fake.records[file.path] = old
        session.lock()
        let beforeLock = fake.writes
        during = { session.lock() }
        session.unlock(password)
        try await settle()
        require(session.document == nil && fake.writes == beforeLock, "たずねているあいだのロックのあとに書いた")
        session.unlock(password)
        try await settle()
        asked = []

        // 外でパスフレーズが変わって開けなくても、登録は消さない。正しいパスフレーズで開くと更新するかたずねる。
        fake.records[file.path] = EnrolledPassphrase(passphrase: Data("古い架空の合言葉".utf8), enteredAt: Date())
        session.lock()
        try await fake.answer(2, .verified(()), completion: session.unlockWithBiometrics())
        try await settle()
        require(session.document == nil && session.message?.hasPrefix("登録したパスフレーズでは開けませんでした") == true && fake.records[file.path] != nil, "開けなくても登録を残す")
        session.message = nil
        session.unlock(password)
        try await settle()
        require(asked == [.unusable] && fake.records[file.path]?.passphrase == secret, "正しいパスフレーズで包み直す")
        asked = []

        // 登録を使えなかったら（指紋の登録が変わったなど）、次にパスフレーズで開いたときにたずねる。
        session.lock()
        try await fake.answer(3, .failed(EnrollmentStore.unusable), completion: session.unlockWithBiometrics())
        require(session.document == nil && session.message == EnrollmentStore.unusable, "使えない登録")
        session.message = nil
        session.unlock(password)
        try await settle()
        require(asked == [.unusable], "使えなかった登録の更新をたずねる")
        asked = []

        // 記録の日時で期限切れと分かったときも、次にパスフレーズで開いたときにたずねる。別の保管庫を開いても、この保管庫の問いは残る。
        session.lock()
        try await fake.answer(4, .failed(EnrollmentStore.expired), completion: session.unlockWithBiometrics())
        session.message = nil
        let another = root.appendingPathComponent("指紋の試験の問いを残す別の保管庫.age")
        try VaultFile.write(original, to: another, expected: nil)
        session.selectFile(another)
        session.unlock(password)
        try await settle()
        require(session.document != nil && asked.isEmpty, "別の保管庫でたずねた")
        session.lock()
        session.selectFile(file)
        session.unlock(password)
        try await settle()
        require(asked == [.expired], "記録の期限切れの更新をたずねる")
        asked = []

        // 取り消しは知らせず、失敗は知らせる。
        session.lock()
        try await fake.answer(5, .cancelled, completion: session.unlockWithBiometrics())
        require(session.document == nil && session.message == nil, "取り消し")
        try await fake.answer(6, .failed("架空の失敗"), completion: session.unlockWithBiometrics())
        require(session.document == nil && session.message == "架空の失敗", "失敗")
        session.message = nil

        // 照合中にロックの要求があれば、その試行を取り消し、遅れた成功では開かない。
        let cancelled = session.unlockWithBiometrics()
        require(session.canCancelUnlock && session.canClose(), "照合中は ⌘L で取り消せる")
        session.requestAutoLock()
        require(fake.attempts[7].cancelled && !session.verifyingBiometrics, "照合中のロック要求で取り消す")
        try await fake.answer(7, .verified(()), completion: cancelled)
        try await settle()
        require(session.document == nil, "取り消した照合の成功で開いた")

        // 照合のあと、復号のあいだにロックの要求があれば開かない。
        _ = session.unlockWithBiometrics()
        try await fake.answer(8, .verified(()), completion: nil)
        for _ in 0..<200 where !session.busy { try await Task.sleep(for: .milliseconds(1)) }
        require(session.busy, "復号中")
        session.requestAutoLock()
        try await settle()
        require(session.document == nil, "復号中のロック要求のあとに開いた")

        // 照合のあと、復号のあいだに手動でロックしたり別の保管庫に切り替えたりしても開かない。
        _ = session.unlockWithBiometrics()
        try await fake.answer(9, .verified(()), completion: nil)
        for _ in 0..<200 where !session.busy { try await Task.sleep(for: .milliseconds(1)) }
        require(session.busy && session.canCancelUnlock && session.canClose(), "復号中（手動ロック）")
        session.lock()
        try await settle()
        require(session.document == nil && session.url == file, "復号中の手動ロックのあとに開いた")
        let other = root.appendingPathComponent("指紋の試験の別の保管庫.age")
        _ = session.unlockWithBiometrics()
        try await fake.answer(10, .verified(()), completion: nil)
        for _ in 0..<200 where !session.busy { try await Task.sleep(for: .milliseconds(1)) }
        require(session.busy, "復号中（切り替え）")
        session.selectFile(other)
        try await settle()
        require(session.document == nil && session.url == other, "復号中に切り替えたのに元の保管庫を開いた")
        session.selectFile(file)

        // 照合中は空の保管庫を作れない。
        let pending = session.unlockWithBiometrics()
        require(!session.canCreateVault, "照合中に空の保管庫を作れる")
        session.beginCreateVault()
        require(!session.creatingVault, "照合中に作成を始めた")

        // 指紋を待つあいだに期限を越えたら、取り出せても開かない。
        let enteredAt = fake.records[file.path]!.enteredAt
        clock = enteredAt.addingTimeInterval(Enrollments.passphraseInterval)
        try await fake.answer(11, .verified(()), completion: pending)
        require(session.document == nil && !session.busy && session.message == EnrollmentStore.expired && session.enrollmentState == .expired, "照合中に期限を越えたのに開いた")
        session.message = nil
        clock = nil

        // パスフレーズを変えたら、更新するかたずねる。受け入れれば新しいパスフレーズで包み直す。
        session.unlock(password)
        try await settle()
        require(asked == [.expired], "照合中に期限を越えた登録の更新をたずねる")
        asked = []
        let interim = "指紋の試験の途中の合言葉"
        session.beginPassphraseChange()
        session.changePassphrase(interim, confirmation: interim)
        try await settle()
        require(asked == [.passphraseChanged] && fake.records[file.path]?.passphrase == Data(interim.utf8), "パスフレーズの変更で包み直す")
        // 保存しているあいだに自動ロックを要求されたら、たずねずにロックし、古いパスフレーズを包んだ登録を消す。
        let saving = "指紋の試験の保存中の合言葉"
        session.beginPassphraseChange()
        session.changePassphrase(saving, confirmation: saving)
        session.requestAutoLock()
        try await settle()
        require(asked == [.passphraseChanged] && session.document == nil && fake.records[file.path] == nil, "自動ロックを待つあいだにたずねた")
        session.unlock(saving)
        try await settle()
        require(session.document != nil && asked == [.passphraseChanged], "登録がないのにたずねた")
        session.setTouchIDUnlock(true)
        // たずねているあいだに自動ロックされたら、受け入れても登録せず、古い登録を消す。
        let interrupted = "指紋の試験の中断した合言葉"
        session.beginPassphraseChange()
        during = { session.requestAutoLock() }
        session.changePassphrase(interrupted, confirmation: interrupted)
        try await settle()
        require(asked == [.passphraseChanged, .passphraseChanged] && fake.records[file.path] == nil && session.document == nil, "たずねているあいだの自動ロックのあとに古い登録が残った")
        session.unlock(interrupted)
        try await settle()
        session.setTouchIDUnlock(true)
        // 断れば、古いパスフレーズを包んだ登録を消す。
        accept = false
        let replacement = "指紋の試験の新しい合言葉"
        session.beginPassphraseChange()
        session.changePassphrase(replacement, confirmation: replacement)
        try await settle()
        require(asked == [.passphraseChanged, .passphraseChanged, .passphraseChanged] && fake.records[file.path] == nil && !session.touchIDUnlockEnabled, "断ったら古い登録を消す")
        session.setTouchIDUnlock(true)
        require(fake.records[file.path]?.passphrase == Data(replacement.utf8), "変更のあとに有効にし直せる")
        accept = true
        asked = []
        session.lock()

        // 新しく作った保管庫の場所に古い登録が残っていて消せなければ、知らせて、新しいパスフレーズで包み直さない。
        let blocked = root.appendingPathComponent("指紋の試験で古い登録を消せない保管庫.age")
        let stale = EnrolledPassphrase(passphrase: Data("前の保管庫".utf8), enteredAt: Date())
        fake.records[blocked.path] = stale
        fake.failRemoval = true
        session.createVault(at: blocked, password: password)
        try await settle()
        require(session.document != nil && fake.records[blocked.path]?.passphrase == stale.passphrase && session.message?.contains("登録を消せませんでした") == true, "古い登録を消せなかったとき")
        session.message = nil
        fake.failRemoval = false
        session.lock()

        // 新しく作った保管庫の場所に古い登録が残っていれば消す。
        let created = root.appendingPathComponent("指紋の試験で作る保管庫.age")
        fake.records[created.path] = stale
        session.createVault(at: created, password: password)
        try await settle()
        require(session.document != nil && fake.records[created.path] == nil && !session.touchIDUnlockEnabled, "作成した場所の古い登録を消す")
        session.setTouchIDUnlock(true)
        require(fake.records[created.path]?.passphrase == secret, "作成直後に登録できる")
        session.lock()

        // Touch ID で開けなかったあとに Touch ID で開けたら、次にパスフレーズで開いてもたずねない。
        asked = []
        try await fake.answer(12, .failed(EnrollmentStore.unusable), completion: session.unlockWithBiometrics())
        session.message = nil
        try await fake.answer(13, .verified(()), completion: session.unlockWithBiometrics())
        try await settle()
        require(session.document != nil, "Touch ID で開く（作った保管庫）")
        session.lock()
        session.unlock(password)
        try await settle()
        require(session.document != nil && asked.isEmpty, "Touch ID で開けたあとにたずねた")
        session.lock()

        // Touch ID が使えない Mac では、登録も解錠もできない。
        biometrics.available = false
        session.selectFile(file)
        require(!session.canUnlockWithBiometrics, "Touch ID がない Mac では開くボタンを出さない")
        session.unlock(replacement)
        try await settle()
        // 登録済みなら、Touch ID が使えなくても解除はできる。解除したあとは登録できない。
        require(session.touchIDUnlockEnabled && session.canToggleTouchIDUnlock, "Touch ID が使えなくても解除できる")
        session.setTouchIDUnlock(false)
        require(fake.records[file.path] == nil && !session.canToggleTouchIDUnlock, "Touch ID がない Mac では登録できない")
        session.lock()
    }
}
