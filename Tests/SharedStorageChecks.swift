import Foundation
import CryptoKit
import Darwin

extension RoundTrip {
    static func checkSharedStorage(in root: URL) throws {
        let manager = FileManager.default
        let folder = root.appendingPathComponent("共有用の保存先", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent("共有.age")
        let local = root.appendingPathComponent("共有用の記録", isDirectory: true)
        let id = "B47C58B575E04CD18CB33756B3CFE671"
        let storage = SharedVaultStorage(root: local, vaultID: id)
        let lock = storage.backups.appendingPathComponent(".kagitaba.lock")
        let versions = (0...12).map { Data([UInt8($0)]) }

        func requireLocked() {
            let fd = open(lock.path, O_RDWR | O_NOFOLLOW)
            require(fd >= 0, "この Mac にロックファイルがありません。")
            defer { close(fd) }
            require(flock(fd, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK, "保管庫のロックが外れています。")
        }

        func save(_ index: Int) throws {
            let expected = index == 0 ? nil : SHA256.hash(data: versions[index - 1])
            var checked = false
            var committed = false
            let result = try VaultFile.writeShared(versions[index], to: file, expected: expected, storage: storage, check: {
                requireLocked()
                require(!checked, "保存前の検査が重複しました。")
                checked = true
            }, commit: { data in
                requireLocked()
                require(checked && !committed, "検査と記録の順序が違います。")
                require(try data == versions[index] && data == VaultFile.read(file), "読み戻した暗号文が違います。")
                committed = true
            })
            require(result.synced && !result.backupsLeft && committed, "共有用の保存が完了しませんでした。")
        }

        try save(0)
        require(storage.directory.path == local.path + "/Shared/Vaults/" + id &&
                storage.backups.path == storage.directory.path + "/Backups", "保管庫ごとの保存場所が違います。")
        for dir in [local, local.appendingPathComponent("Shared"), local.appendingPathComponent("Shared/Vaults"),
                    storage.directory, storage.backups] {
            let attrs = try manager.attributesOfItem(atPath: dir.path)
            require((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o700, "共有用のフォルダの権限が 0700 ではありません。")
        }
        require(try manager.contentsOfDirectory(atPath: storage.backups.path) == [lock.lastPathComponent],
                "新規作成でバックアップが作られました。")

        // 保存を中止したときは本体もバックアップも変わらず、記録も更新されない。
        enum Failure: Error { case check, commit }
        func reject(_ expected: SHA256.Digest?, check: () throws -> Void = {}) throws {
            try VaultFile.writeShared(versions[1], to: file, expected: expected, storage: storage, check: check,
                                      commit: { _ in fatalError("保存の中止後に記録が更新されました。") })
            fatalError("保存が中止されませんでした。")
        }
        do { try reject(nil) } catch VaultError.exists {}
        do { try reject(SHA256.hash(data: versions[1])) } catch VaultError.conflict {}
        let initial = SHA256.hash(data: versions[0])
        do { try reject(initial) { throw Failure.check } } catch Failure.check {}
        require(chmod(storage.backups.path, 0o755) == 0, "バックアップのフォルダの権限を変更できません。")
        do { try reject(initial) } catch VaultError.backup {}
        require(chmod(storage.backups.path, 0o700) == 0, "バックアップのフォルダの権限を元に戻せません。")
        require(try VaultFile.read(file) == versions[0], "保存の中止後に本体が変わりました。")
        require(try manager.contentsOfDirectory(atPath: storage.backups.path) == [lock.lastPathComponent],
                "保存の中止後にバックアップが残りました。")

        for index in 1...12 { try save(index) }
        require(try manager.contentsOfDirectory(atPath: folder.path) == [file.lastPathComponent],
                "共有フォルダに保管庫以外のファイルが残りました。")
        let fd = open(storage.backups.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        require(fd >= 0, "バックアップのフォルダを開けません。")
        defer { close(fd) }
        let names = VaultFile.backupNames(in: fd) ?? []
        let saved = try names.map { try VaultFile.read(at: fd, name: $0) }
        require(saved == Array(versions[2..<12]), "直前の10世代が保存されていません。")

        // 記録の更新に失敗しても、本体は置き換え済みである。
        do {
            try VaultFile.writeShared(versions[0], to: file, expected: SHA256.hash(data: versions[12]), storage: storage,
                                      check: {}, commit: { _ in throw Failure.commit })
            fatalError("記録の更新エラーが返されませんでした。")
        } catch Failure.commit {}
        require(try VaultFile.read(file) == versions[0], "記録の更新エラーで本体が元に戻りました。")

        let own = folder.appendingPathComponent(".kagitaba-shared-\(id)-\(UUID().uuidString).partial")
        let other = folder.appendingPathComponent(".kagitaba-shared-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA-\(UUID().uuidString).partial")
        let personal = folder.appendingPathComponent(".kagitaba-\(UUID().uuidString).partial")
        for url in [own, other, personal] {
            require(VaultFile.isReserved(url.lastPathComponent.uppercased()), "一時ファイルの名前が予約されていません。")
            try versions[0].write(to: url)
        }
        try save(1)
        require(!manager.fileExists(atPath: own.path) && manager.fileExists(atPath: other.path) && manager.fileExists(atPath: personal.path),
                "共有用の保存で消された一時ファイルの範囲が違います。")
        try VaultFile.write(versions[0], to: folder.appendingPathComponent("個人.age"), expected: nil)
        require(!manager.fileExists(atPath: personal.path) && manager.fileExists(atPath: other.path),
                "個人用の保存で消された一時ファイルの範囲が違います。")
    }
}
