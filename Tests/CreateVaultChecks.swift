import Foundation

extension RoundTrip {
    // 空の保管庫を作り、開き直し、最初の項目を追加して保存する。既存のファイルは上書きしない。
    @MainActor
    static func checkCreateVault(in root: URL) async throws {
        let session = VaultSession()
        func settle() async throws { while session.busy { try await Task.sleep(for: .milliseconds(20)) } }
        let password = "新しく使い始める架空の合言葉"
        let file = root.appendingPathComponent("新しい保管庫.age")

        for (candidate, confirmation) in [("", ""), ("片方", "他方"), ("é", "e\u{301}"), (String(repeating: "a", count: 65537), String(repeating: "a", count: 65537))] {
            require(VaultSession.newPassphraseProblem(candidate, confirmation: confirmation) != nil, "無効な新しいパスフレーズを受理")
        }
        require(VaultSession.newPassphraseProblem(String(repeating: "a", count: 65536), confirmation: String(repeating: "a", count: 65536)) == nil, "上限の長さ")

        require(session.canCreateVault, "保管庫を開いていないときは作れる")
        session.beginCreateVault()
        session.requestAutoLock()
        require(!session.creatingVault, "自動ロックで作成を取り消す")

        session.createVault(at: file, password: password)
        try await settle()
        guard let created = session.document else { fatalError("作成した保管庫を開いていない: \(session.message ?? "")") }
        require(created.entries.isEmpty && !session.dirty && session.url == file && !session.canCreateVault, "作成後の状態")
        let plain = try VaultCodec.transform(1, VaultFile.read(file), Data(password.utf8))
        require(String(decoding: plain, as: UTF8.self) == "{\"kind\":\"header\",\"schema\":2}\n{\"kind\":\"summary\"}\n", "空の保管庫の中身")
        do { _ = try VaultCodec.transform(1, VaultFile.read(file), Data("誤り".utf8)); fatalError("誤ったパスフレーズで開けた") } catch VaultError.unlock {}

        // 最初の項目を追加して保存し、開き直す。
        session.startEdit(new: .login)
        guard let draft = session.draft else { fatalError("最初の項目の追加") }
        draft.title = "最初の項目"
        try session.apply(draft, .init(title: draft.title, website: ""))
        session.save(asCopy: false)
        try await settle()
        session.lock()
        session.selectFile(file)
        session.unlock(password)
        try await settle()
        require(session.document?.entries.map(\.title) == ["最初の項目"], "最初の項目を保存して開き直す")
        session.lock()

        // 既存の保管庫 A を選んだまま、既存のファイル B の名前で作ろうとしても作らず、A の選択と B の内容を保つ。
        let other = root.appendingPathComponent("既存のファイル.age")
        try VaultFile.write(Data("既存の内容".utf8), to: other, expected: nil)
        session.selectFile(file)
        session.createVault(at: other, password: "別の架空の合言葉")
        try await settle()
        require(session.document == nil && session.url == file && session.message == VaultError.exists.errorDescription, "同名のファイルでは作らない")
        require(try VaultFile.read(other) == Data("既存の内容".utf8), "既存のファイルを上書きしない")
        session.message = nil

        // 書き込み中の再実行は受け付けない。書き込み中のロック要求は、作成後に保管庫をロックする。
        let first = root.appendingPathComponent("一つ目.age"), second = root.appendingPathComponent("二つ目.age")
        let fresh = VaultSession()
        fresh.createVault(at: first, password: password)
        fresh.createVault(at: second, password: password)
        fresh.beginCreateVault()
        require(fresh.busyMessage == "保管庫を作っています" && !fresh.creatingVault, "作成中の表示と二重実行の防止")
        fresh.requestAutoLock()
        while fresh.busy { try await Task.sleep(for: .milliseconds(20)) }
        require(FileManager.default.fileExists(atPath: first.path) && !FileManager.default.fileExists(atPath: second.path), "二つ目を作らない")
        require(fresh.document == nil, "作成中に要求したロックを作成後に行う")

        // ディレクトリの同期だけに失敗した場合は、作成した保管庫を開いたまま未保存として警告する。
        let unsynced = VaultSession(writeArchive: { data, target, expected, purge in
            _ = try VaultFile.write(data, to: target, expected: expected, purgeBackups: purge)
            return VaultFile.Outcome(synced: false)
        })
        unsynced.createVault(at: root.appendingPathComponent("同期失敗.age"), password: password)
        while unsynced.busy { try await Task.sleep(for: .milliseconds(20)) }
        require(unsynced.document != nil && unsynced.dirty && unsynced.message == VaultError.durability.errorDescription, "同期失敗の警告")
    }
}
