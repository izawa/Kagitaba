import Foundation

/// 試験で指紋の照合を差し替える。試行ごとに、取り消されたかを記録し、試験が結果を返すまで保留する。
@MainActor
final class FakeBiometrics {
    final class Attempt {
        let reason: String
        let key: Data
        var cancelled = false
        var continuation: CheckedContinuation<BiometricOutcome<Void>, Never>?
        init(_ reason: String, key: Data) { self.reason = reason; self.key = key }
    }

    var available = true
    /// false のあいだ、鍵を作れない。
    var keysAvailable = true
    /// 作った鍵。照合で使われた鍵と照らし合わせる。
    private(set) var keys: [Data] = []
    private(set) var attempts: [Attempt] = []

    var gate: Biometrics {
        Biometrics(
            available: { self.available },
            makeKey: {
                guard self.keysAvailable else { return nil }
                let key = Data("架空の鍵\(self.keys.count)".utf8)
                self.keys.append(key)
                return key
            },
            begin: { reason, key in
                let attempt = Attempt(reason, key: key)
                self.attempts.append(attempt)
                let result = Task { @MainActor in
                    await withCheckedContinuation { attempt.continuation = $0 }
                }
                return BiometricAttempt(result: result, cancel: { attempt.cancelled = true })
            })
    }

    /// 試行 index に結果を返し、Session がその完了を処理し終えるまで待つ。
    func answer(_ index: Int, _ outcome: BiometricOutcome<Void>, completion: Task<Void, Never>?) async throws {
        let attempt = attempts[index]
        for _ in 0..<200 where attempt.continuation == nil { try await Task.sleep(for: .milliseconds(5)) }
        attempt.continuation!.resume(returning: outcome)
        attempt.continuation = nil
        await completion?.value
    }
}

extension RoundTrip {
    /// 画面だけを隠したときに、指紋の照合で表示を戻す。照合のあいだにロック要求があれば、その試行を取り消して結果を使わない。
    @MainActor
    static func checkBiometricResume(at file: URL, original: Data, password: String) async throws {
        let fake = FakeBiometrics()
        let session = VaultSession(biometrics: fake.gate)
        func settle() async throws { while session.busy { try await Task.sleep(for: .milliseconds(10)) } }
        func hideWithEdit() throws {
            session.selectFirstItem()
            session.startEdit()
            guard let draft = session.draft else { fatalError("編集開始") }
            draft.title = "指紋の試験の編集"
            try session.apply(draft)
            session.requestAutoLock()
        }
        try VaultFile.write(original, to: file, expected: nil)
        session.selectFile(file)
        require(!session.canResumeWithBiometrics, "ロック中は指紋で戻れない")
        session.unlock(password)
        try await settle()
        require(!session.canResumeWithBiometrics, "開いているときは指紋で戻る対象がない")
        try hideWithEdit()
        require(session.screenLocked && session.canResumeWithBiometrics, "画面を隠したら指紋で戻れる")
        fake.available = false
        require(!session.canResumeWithBiometrics, "指紋が使えない Mac ではボタンを出さない")
        fake.available = true

        // 照合に成功すれば表示を戻す。照合中は二重に始めず、パスフレーズでの復帰も受け付けない。
        let first = session.resumeWithBiometrics()
        require(session.verifyingBiometrics && !session.canResumeWithBiometrics, "照合中")
        require(session.resumeWithBiometrics() == nil, "照合を二重に始めた")
        session.resume(password)
        require(fake.attempts.count == 1 && fake.attempts[0].reason == "「\(file.lastPathComponent)」の編集に戻る", "照合の数と説明")
        require(fake.keys.count == 1 && fake.attempts[0].key == fake.keys[0], "開くときに作った鍵で照合する")
        require(session.screenLocked, "照合中にパスフレーズで戻った")
        try await fake.answer(0, .verified(()), completion: first)
        require(!session.screenLocked && session.dirty && !session.verifyingBiometrics && session.message == nil, "指紋で戻る")

        // 取り消しは何も知らせず、失敗は知らせる。どちらも隠したまま。
        session.requestAutoLock()
        try await fake.answer(1, .cancelled, completion: session.resumeWithBiometrics())
        require(session.screenLocked && session.message == nil, "取り消し")
        try await fake.answer(2, .failed("架空の失敗"), completion: session.resumeWithBiometrics())
        require(session.screenLocked && session.message == "架空の失敗", "失敗")
        session.message = nil

        // 始めた直後に自動ロックの要求があれば、その試行を取り消し、遅れて成功が届いても戻さない。
        let early = session.resumeWithBiometrics()
        session.requestAutoLock()
        require(fake.attempts[3].cancelled && !session.verifyingBiometrics, "始めた直後の試行を取り消す")
        try await fake.answer(3, .verified(()), completion: early)
        require(session.screenLocked, "取り消した試行の成功で戻した")

        // A を取り消して B を始め、A が遅れて完了しても B の状態は変わらない。次のロックで取り消すのは B。
        let a = session.resumeWithBiometrics()          // 試行 4
        session.requestAutoLock()
        let b = session.resumeWithBiometrics()          // 試行 5
        try await fake.answer(4, .verified(()), completion: a)
        require(session.screenLocked && session.verifyingBiometrics, "A の遅い成功で B の状態が変わった")
        session.requestAutoLock()
        require(fake.attempts[5].cancelled && !session.verifyingBiometrics, "次のロックで B を取り消す")
        try await fake.answer(5, .failed("B の失敗"), completion: b)
        require(session.screenLocked && session.message == nil, "取り消した B の失敗を知らせた")

        // 照合中に直接ロックしても取り消す。同じ保管庫を開き直して隠したあとに古い成功が届いても戻さない。
        let stale = session.resumeWithBiometrics()      // 試行 6
        session.lock()
        require(fake.attempts[6].cancelled && session.document == nil && !session.verifyingBiometrics, "照合中のロック")
        session.unlock(password)
        try await settle()
        try hideWithEdit()
        try await fake.answer(6, .verified(()), completion: stale)
        require(session.screenLocked && session.canResumeWithBiometrics, "開き直したあとに古い成功で戻した")
        session.resume(password)
        require(fake.keys.count == 2, "開き直すと鍵を作り直す")

        // 隠したあとにパスフレーズで戻っても、鍵は作り直さない（戻る前に足された指紋を認めない）。
        try hideWithEdit()
        session.resume(password)
        try hideWithEdit()
        require(fake.keys.count == 2 && session.canResumeWithBiometrics, "パスフレーズで戻っても鍵を作り直さない")
        session.resume(password)
        session.lock()

        // 鍵を作れなければ、Touch ID で戻るボタンを出さない。
        fake.keysAvailable = false
        session.unlock(password)
        try await settle()
        try hideWithEdit()
        require(session.screenLocked && !session.canResumeWithBiometrics && session.resumeWithBiometrics() == nil, "鍵がなければ指紋で戻れない")
        session.resume(password)
        session.lock()
        require(!session.canResumeWithBiometrics, "ロックで鍵を捨てる")
    }
}
