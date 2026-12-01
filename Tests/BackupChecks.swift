import Foundation
import CryptoKit
import Darwin

extension RoundTrip {
    /// バックアップのディレクトリにある世代の名前を、古い順に返す。
    static func backupNames(of file: URL) -> [String] {
        let fd = open(file.deletingLastPathComponent().appendingPathComponent(VaultFile.backupDirectoryName(for: file.lastPathComponent)).path,
                      O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        return VaultFile.backupNames(in: fd) ?? []
    }

    /// バックアップのディレクトリにあるすべての名前。実装の一覧とは別に、FileManager で読む。
    static func allEntries(of file: URL) -> [String] {
        let dir = file.deletingLastPathComponent().appendingPathComponent(VaultFile.backupDirectoryName(for: file.lastPathComponent))
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    static func backups(of file: URL) throws -> [Data] {
        let dir = file.deletingLastPathComponent().appendingPathComponent(VaultFile.backupDirectoryName(for: file.lastPathComponent))
        return try backupNames(of: file).map { try VaultFile.read(dir.appendingPathComponent($0)) }
    }

    static func checkBackups(in root: URL) async throws {
        let folder = root.appendingPathComponent("バックアップ試験", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent("保管庫.age")
        let backupDir = folder.appendingPathComponent(VaultFile.backupDirectoryName(for: file.lastPathComponent))
        let versions = (0...12).map { Data("版\($0)".utf8) }

        // 新しく作るときと別名保存では世代を作らない。
        try VaultFile.write(versions[0], to: file, expected: nil)
        require(!FileManager.default.fileExists(atPath: backupDir.path), "新規作成で世代を作った")

        // 上書きのたびに置き換える前の版を残し、新しい順に10世代だけを残す。
        for n in 1...12 {
            try VaultFile.write(versions[n], to: file, expected: SHA256.hash(data: versions[n - 1]))
        }
        let generations = VaultFile.backupGenerations
        require(try backups(of: file) == Array(versions[(12 - generations)..<12]), "世代の内容と順序")
        let attrs = try FileManager.default.attributesOfItem(atPath: backupDir.path)
        require((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o700, "世代のディレクトリの権限")
        let first = backupDir.appendingPathComponent(backupNames(of: file)[0])
        require((try FileManager.default.attributesOfItem(atPath: first.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600, "世代の権限")

        // 版の競合では世代を増やさない。
        let before = backupNames(of: file)
        do { try VaultFile.write(versions[0], to: file, expected: SHA256.hash(data: versions[0])); fatalError("競合を上書き") } catch VaultError.conflict {}
        require(backupNames(of: file) == before, "競合で世代を作った")

        // 同じ内容をもう一度保存しても、最新の世代と同じ版は重ねない。
        try VaultFile.write(versions[12], to: file, expected: SHA256.hash(data: versions[12]))
        let afterSame = try backups(of: file)
        require(afterSame.last == versions[12], "同じ内容の保存で世代を作らない")
        try VaultFile.write(versions[12], to: file, expected: SHA256.hash(data: versions[12]))
        require(try backups(of: file) == afterSame, "最新の世代と同じ版を重ねた")

        // 時計が戻っても、新しい世代は最新の世代より後ろに並び、古い世代として消されない。
        try Data("未来の日時の世代".utf8).write(to: backupDir.appendingPathComponent("29991231-235959.age"))
        try VaultFile.write(versions[12], to: file, expected: SHA256.hash(data: versions[12]))
        require(try backupNames(of: file).last == "29991231-235959-2.age" && backups(of: file).last == versions[12], "時計が戻ったときの順序")

        // 日時の名前でも、シンボリックリンクや4桁を超える番号は世代として数えず、10世代の枠を使わない。
        let target = folder.appendingPathComponent("リンク先.txt")
        try Data("リンク先".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: backupDir.appendingPathComponent("39991231-235959.age"), withDestinationURL: target)
        try Data("番号が大きい".utf8).write(to: backupDir.appendingPathComponent("29991231-235959-99999.age"))
        let counted = backupNames(of: file)
        try VaultFile.write(versions[11], to: file, expected: SHA256.hash(data: versions[12]))   // 最新の世代と同じ版なので作らない
        require(backupNames(of: file) == counted, "最新の世代と同じ版を重ねた")
        try VaultFile.write(versions[10], to: file, expected: SHA256.hash(data: versions[11]))
        require(backupNames(of: file) == Array(counted.dropFirst()) + ["29991231-235959-3.age"], "規則外の名前で世代を余計に消した")
        require(try VaultFile.read(target) == Data("リンク先".utf8), "リンク先を変えた")

        // 命名規則に合わないファイルは消さない。すべて消すときは、置き換える前の版も、強制終了で残った一時ファイルも残さない。
        let memo = backupDir.appendingPathComponent("メモ.txt")
        try Data("利用者のメモ".utf8).write(to: memo)
        try Data("古い版の複製".utf8).write(to: backupDir.appendingPathComponent(".kagitaba-\(UUID().uuidString).partial"))
        try Data("一時ファイルに似た名前のメモ".utf8).write(to: backupDir.appendingPathComponent(".kagitaba-メモ.partial"))
        // 保管庫のフォルダに強制終了で残った一時ファイルも消す。本体とハードリンクでつながったものは、名前だけを消す。
        let stale = folder.appendingPathComponent(".kagitaba-\(UUID().uuidString).partial")
        try Data("古い保管庫の複製".utf8).write(to: stale)
        let hardLinked = folder.appendingPathComponent(".kagitaba-\(UUID().uuidString).partial")
        try FileManager.default.linkItem(at: file, to: hardLinked)
        let lookalike = folder.appendingPathComponent(".kagitaba-メモ.partial")
        try Data("一時ファイルに似た名前のメモ".utf8).write(to: lookalike)
        let outcome = try VaultFile.write(versions[1], to: file, expected: SHA256.hash(data: versions[10]), purgeBackups: true)
        require(!outcome.backupsLeft && allEntries(of: file) == [".kagitaba-メモ.partial", ".kagitaba.lock", "29991231-235959-99999.age", "39991231-235959.age", "メモ.txt"], "世代をすべて消す")
        require(!FileManager.default.fileExists(atPath: stale.path) && !FileManager.default.fileExists(atPath: hardLinked.path) &&
                FileManager.default.fileExists(atPath: lookalike.path), "保管庫のフォルダの一時ファイルを消す")
        try FileManager.default.removeItem(at: lookalike)
        require(try FileManager.default.fileExists(atPath: memo.path) && VaultFile.read(file) == versions[1], "規則外のファイルと本体")
        // 同じ日時の番号を使い切っていたら、読めない名前の世代を作らずに保存を中止する。
        try Data("番号の上限".utf8).write(to: backupDir.appendingPathComponent("49991231-235959-9999.age"))
        do { try VaultFile.write(versions[2], to: file, expected: SHA256.hash(data: versions[1])); fatalError("上限を超える番号を付けた") } catch VaultError.backup {}
        require(try VaultFile.read(file) == versions[1], "番号の上限での本体")
        let lone = folder.appendingPathComponent("世代なし.age")
        try VaultFile.write(versions[0], to: lone, expected: nil)
        require(try !VaultFile.write(versions[1], to: lone, expected: SHA256.hash(data: versions[0]), purgeBackups: true).backupsLeft, "世代がないときの削除")
        require(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(VaultFile.backupDirectoryName(for: "世代なし.age")).path), "削除だけで世代のディレクトリを作った")
        // 通常の保存でも、保管庫のフォルダの一時ファイルを消す。
        let leftover = folder.appendingPathComponent(".kagitaba-\(UUID().uuidString).partial")
        try Data("古い保管庫の複製".utf8).write(to: leftover)
        try VaultFile.write(versions[2], to: lone, expected: SHA256.hash(data: versions[1]))
        require(!FileManager.default.fileExists(atPath: leftover.path), "通常の保存で一時ファイルを消す")
        // 一時ファイルの名前でもシンボリックリンクは消さず、すべて消すときは残ったと伝える。
        let linkedPartial = folder.appendingPathComponent(".kagitaba-\(UUID().uuidString).partial")
        try FileManager.default.createSymbolicLink(at: linkedPartial, withDestinationURL: target)
        require(try VaultFile.write(versions[3], to: lone, expected: SHA256.hash(data: versions[2]), purgeBackups: true).backupsLeft, "消せない一時ファイルを伝えない")
        require(try VaultFile.read(target) == Data("リンク先".utf8), "一時ファイルの名前のリンク先を変えた")
        try FileManager.default.removeItem(at: linkedPartial)
        // 一時ファイルの名前（大文字と小文字は区別しない）は、保管庫の保存先に使えない。
        for reserved in [".kagitaba-\(UUID().uuidString).partial", ".Kagitaba-\(UUID().uuidString.lowercased()).PARTIAL"] {
            do { try VaultFile.write(versions[0], to: folder.appendingPathComponent(reserved), expected: nil); fatalError("一時ファイルの名前で保存した") } catch VaultError.reservedName {}
            require(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(reserved).path), "一時ファイルの名前の保存先を作った")
        }
        // バックアップのフォルダのロックを別の保存が持っていれば、保存を中止する。
        let held = open(folder.appendingPathComponent(VaultFile.backupDirectoryName(for: "世代なし.age")).appendingPathComponent(".kagitaba.lock").path, O_RDONLY)
        require(held >= 0 && flock(held, LOCK_EX | LOCK_NB) == 0, "バックアップのフォルダのロック")
        do { try VaultFile.write(versions[4], to: lone, expected: SHA256.hash(data: versions[3])); fatalError("バックアップのフォルダのロック中に保存した") } catch VaultError.busy {}
        close(held)
        require(try VaultFile.read(lone) == versions[3], "ロック中の本体")
        // すべて消すときにバックアップのフォルダにロックファイルを作れなければ、本体は更新し、消し残しとして伝える。
        let readOnly = folder.appendingPathComponent(VaultFile.backupDirectoryName(for: "世代なし.age"))
        try FileManager.default.removeItem(at: readOnly.appendingPathComponent(".kagitaba.lock"))
        chmod(readOnly.path, 0o500)
        let rotated = try VaultFile.write(versions[4], to: lone, expected: SHA256.hash(data: versions[3]), purgeBackups: true)
        chmod(readOnly.path, 0o700)
        require(try rotated.backupsLeft && VaultFile.read(lone) == versions[4], "ロックを取れないバックアップのフォルダ")

        // 世代のディレクトリがシンボリックリンクか、ほかの利用者が書き込めるときは保存しない。
        let linked = folder.appendingPathComponent("リンク.age")
        try VaultFile.write(versions[0], to: linked, expected: nil)
        let elsewhere = root.appendingPathComponent("世代の置き場所の外", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent(VaultFile.backupDirectoryName(for: "リンク.age")), withDestinationURL: elsewhere)
        do { try VaultFile.write(versions[1], to: linked, expected: SHA256.hash(data: versions[0])); fatalError("リンク先に世代を作った") } catch VaultError.backup {}
        require(try VaultFile.read(linked) == versions[0] && FileManager.default.contentsOfDirectory(atPath: elsewhere.path).isEmpty, "リンクのときの本体")
        let exposed = folder.appendingPathComponent("開放.age")
        try VaultFile.write(versions[0], to: exposed, expected: nil)
        let openDir = folder.appendingPathComponent(VaultFile.backupDirectoryName(for: "開放.age"))
        try FileManager.default.createDirectory(at: openDir, withIntermediateDirectories: false)
        chmod(openDir.path, 0o777)
        do { try VaultFile.write(versions[1], to: exposed, expected: SHA256.hash(data: versions[0])); fatalError("書き込める場所に世代を作った") } catch VaultError.backup {}
        require(try VaultFile.read(exposed) == versions[0], "権限が不正なときの本体")
        let purged = try VaultFile.write(versions[1], to: exposed, expected: SHA256.hash(data: versions[0]), purgeBackups: true)
        require(purged.backupsLeft, "消せない世代のディレクトリを伝えない")

        try await checkBackupsOnPassphraseChange(in: folder)
    }

    /// パスフレーズを変えても世代は変更前のパスフレーズで開け、削除を選ぶとすべて消える。
    @MainActor
    static func checkBackupsOnPassphraseChange(in folder: URL) async throws {
        let file = folder.appendingPathComponent("鍵の変更.age")
        let (first, second, third) = ("一つ目の架空の合言葉", "二つ目の架空の合言葉", "三つ目の架空の合言葉")
        let session = VaultSession()
        func settle() async throws { while session.busy { try await Task.sleep(for: .milliseconds(20)) } }
        session.createVault(at: file, password: first)
        try await settle()
        let created = try VaultFile.read(file)
        session.beginPassphraseChange()
        session.changePassphrase(second, confirmation: second)
        try await settle()
        require(session.message == "パスフレーズを変更しました。", "変更の通知")
        require(try backups(of: file) == [created], "変更前の版を世代に残す")
        _ = try VaultCodec.transform(1, backups(of: file)[0], Data(first.utf8))
        session.message = nil
        session.beginPassphraseChange()
        session.changePassphrase(third, confirmation: third, removeBackups: true)
        try await settle()
        require(session.message == "パスフレーズを変更し、古いバックアップを削除しました。", "削除の通知")
        require(backupNames(of: file).isEmpty, "変更時に世代を消す")
        _ = try VaultCodec.transform(1, VaultFile.read(file), Data(third.utf8))
        session.lock()
    }
}
