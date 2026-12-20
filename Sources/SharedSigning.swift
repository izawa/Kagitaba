import CryptoKit
import Darwin
import Foundation
import Security
import os

/// publicKey は P-256 の公開鍵を X9.63 形式の65バイトで表す。
/// sign はハッシュする前のメッセージに署名し、r と s を連結した64バイトを返す。
struct SharedSigner: Sendable {
    let publicKey: Data
    let sign: @Sendable (Data) throws -> Data

    static func fingerprint(_ publicKey: Data) -> String { SharedFingerprint.hex(publicKey) }
    static func displayFingerprint(_ publicKey: Data) -> String { SharedFingerprint.display(fingerprint(publicKey)) }
}

enum SharedSigningError: LocalizedError {
    case unavailable, invalidRecipient, existing, create, read, write, sign

    var errorDescription: String? {
        switch self {
        case .unavailable: return "この Mac では Secure Enclave が使えないため、署名用の鍵を作成したり読み込んだりできません。"
        case .invalidRecipient: return "復号用の公開鍵の形式が正しくありません。"
        case .existing: return "この復号用の鍵には、すでに署名用の鍵があります。"
        case .create: return "Secure Enclave に署名用の鍵を作れませんでした。"
        case .read: return "署名用の鍵を読み込めません。この Mac で作った鍵か、ファイルのアクセス権が変わっていないか確かめてください。"
        case .write: return "署名用の鍵を保存できません。鍵のフォルダのアクセス権とディスクの空き容量を確かめてください。"
        case .sign: return "この Mac の署名用の鍵で署名できませんでした。"
        }
    }
}

/// 復号用の公開鍵ごとに、署名用の鍵を1つだけ置く。
struct SharedSigningStore: Sendable {
    let available: @Sendable () -> Bool
    let load: @Sendable (SharedKey) throws -> SharedSigner?
    let create: @Sendable (SharedKey) throws -> SharedSigner

    static func secureEnclave(root: URL) -> SharedSigningStore {
        typealias Key = SecureEnclave.P256.Signing.PrivateKey
        @Sendable func signer(_ key: Key) -> SharedSigner {
            SharedSigner(publicKey: key.publicKey.x963Representation) { message in
                do { return try key.signature(for: message).rawRepresentation }
                catch { throw SharedSigningError.sign }
            }
        }
        return files(root: root, available: { SecureEnclave.isAvailable }, generate: {
            guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                               .privateKeyUsage, nil),
                  let key = try? Key(accessControl: access) else { throw SharedSigningError.create }
            return (signer(key), key.dataRepresentation)
        }, restore: { data in
            signer(try Key(dataRepresentation: data))
        })
    }

    /// 試験では鍵を作る処理と復元する処理を差し替え、同じファイル操作を確かめる。
    static func files(root: URL, available: @escaping @Sendable () -> Bool,
                      generate: @escaping @Sendable () throws -> (SharedSigner, Data),
                      restore: @escaping @Sendable (Data) throws -> SharedSigner) -> SharedSigningStore {
        let keys = SharedKeyStore(root: root)
        // 壊れたファイルを丸ごと読み込まないよう、保存と読み込みに同じ上限を設ける。
        let limit = 64 * 1024
        @Sendable func fileURL(_ key: SharedKey) throws -> URL {
            guard SharedKey.isRecipient(key.recipient) else { throw SharedSigningError.invalidRecipient }
            try keys.ready()
            return keys.directory.appendingPathComponent(key.recipient + ".signing")
        }
        return SharedSigningStore(available: available, load: { key in
            let url = try fileURL(key)
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else {
                if errno == ENOENT { return nil }
                throw SharedSigningError.read
            }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  info.st_uid == getuid(), info.st_mode & 0o777 == 0o600, !VaultFile.aclAllows(fd),
                  info.st_size > 0, info.st_size <= limit,
                  let data = try? file.read(upToCount: Int(info.st_size) + 1), data.count == info.st_size
            else { throw SharedSigningError.read }
            guard available() else { throw SharedSigningError.unavailable }
            do { return try restore(data) } catch { throw SharedSigningError.read }
        }, create: { key in
            let url = try fileURL(key)
            guard available() else { throw SharedSigningError.unavailable }
            var info = stat()
            guard lstat(url.path, &info) != 0 else { throw SharedSigningError.existing }
            guard errno == ENOENT else { throw SharedSigningError.write }
            let (signer, data) = try generate()
            guard !data.isEmpty, data.count <= limit else { throw SharedSigningError.create }
            // 一時ファイルに書いて同期してから、上書きしない link で名前を付ける。途中で止まっても、壊れた鍵のファイルを残さない。
            let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(key.recipient).\(UUID().uuidString).partial")
            defer { unlink(tmp.path) }
            do {
                try AttachmentFile.writeNewFile(at: tmp) { file in
                    try file.write(contentsOf: data)
                    try file.synchronize()
                }
            } catch { throw SharedSigningError.write }
            guard link(tmp.path, url.path) == 0 else { throw errno == EEXIST ? SharedSigningError.existing : SharedSigningError.write }
            let dir = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard dir >= 0 else { throw SharedSigningError.write }
            defer { close(dir) }
            guard fsync(dir) == 0 else { throw SharedSigningError.write }
            return signer
        })
    }

    /// 試験用の鍵はメモリにだけ置く。
    static func memory() -> SharedSigningStore {
        let keys = OSAllocatedUnfairLock(initialState: [SharedKey: SharedSigner]())
        return SharedSigningStore(available: { true }, load: { key in
            keys.withLock { $0[key] }
        }, create: { key in
            try keys.withLock { stored in
                guard stored[key] == nil else { throw SharedSigningError.existing }
                let secret = P256.Signing.PrivateKey()
                let signer = SharedSigner(publicKey: secret.publicKey.x963Representation) { message in
                    try secret.signature(for: message).rawRepresentation
                }
                stored[key] = signer
                return signer
            }
        })
    }
}
