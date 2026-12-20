import Foundation
import CryptoKit

/// 共有用の保管庫ごとに、この Mac だけで使うファイルを置く。
struct SharedVaultStorage: Sendable {
    let root: URL
    let vaultID: String

    private var shared: URL { root.appendingPathComponent("Shared", isDirectory: true) }
    private var vaults: URL { shared.appendingPathComponent("Vaults", isDirectory: true) }
    var directory: URL { vaults.appendingPathComponent(vaultID, isDirectory: true) }
    var backups: URL { directory.appendingPathComponent("Backups", isDirectory: true) }

    /// backups が false なら、作業控えを置く保管庫ごとのフォルダまでを用意する。
    func prepare(backups withBackups: Bool = true) throws {
        // パスの一部に使う前に、保管庫 ID が大文字の16進数32桁であることを確かめる。
        guard vaultID.count == 32, vaultID.allSatisfy({ $0.isHexDigit && !$0.isLowercase }),
              ([root, shared, vaults, directory] + (withBackups ? [backups] : [])).allSatisfy(PrivateDirectory.prepare) else {
            throw VaultError.backup
        }
    }

    /// 保存（writeShared）と同じロックを取って body を実行する。この Mac の記録の読み書きを、別の Kagitaba の保存と重ねない。
    func locked<T>(_ body: () throws -> T) throws -> T {
        try withLockedBackups { _ in try body() }
    }

    private func withLockedBackups<T>(_ body: (Int32) throws -> T) throws -> T {
        try prepare()
        let fd = open(backups.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw VaultError.backup }
        defer { close(fd) }
        let lock = try VaultFile.lockFolder(fd, failure: .backup)
        defer { close(lock) }
        return try body(fd)
    }

    /// 保存日時が同じ秒なら、番号が大きいものから順に返す。
    func listBackups() throws -> [String] {
        try withLockedBackups { fd in
            guard let names = VaultFile.backupNames(in: fd) else { throw VaultError.unreadable }
            return names.reversed()
        }
    }

    func readBackup(_ name: String) throws -> Data {
        try withLockedBackups { fd in
            // 一覧を表示したあとに古い世代が消えることがある。選択時にも同じフォルダで確かめる。
            guard VaultFile.backupNames(in: fd)?.contains(name) == true else { throw VaultError.unreadable }
            return try VaultFile.read(at: fd, name: name)
        }
    }

    /// url が、この Mac だけで使うフォルダ（バックアップや作業控え）の中にあるか。
    func contains(_ url: URL) -> Bool {
        let base = directory.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        return url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(base)
    }
}

extension VaultFile {
    /// 保管庫 ID ごとにロックを取り、check で世代を確かめてから保存する。
    /// 同期後に読み戻した暗号文を commit に渡す。commit が失敗しても本体は置き換えたままにする。
    @discardableResult
    static func writeShared(_ encrypted: Data, to url: URL, expected: SHA256.Digest?, storage: SharedVaultStorage,
                            check: () throws -> Void, commit: (Data) throws -> Void) throws -> Outcome {
        try storage.prepare()
        return try write(encrypted, to: url, expected: expected, policy: .shared(vaultID: storage.vaultID, backups: storage.backups),
                         check: check, commit: commit)
    }
}
