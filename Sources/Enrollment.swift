import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// 個人用の保管庫はパスで、共有用の復号鍵は公開鍵の fingerprint で登録を見分ける。
enum EnrollmentTarget: Equatable, Sendable {
    case personal(URL)
    case sharedKey(SharedKey)

    /// キーチェーンのアカウント名は、パスフレーズを包むときの追加認証データにも使う。
    var account: String {
        switch self {
        case .personal(let url): return url.standardizedFileURL.path
        case .sharedKey(let key): return "shared-key:" + key.fingerprint
        }
    }
}

/// Touch ID で取り出したパスフレーズと、それを最後に入力して確かめた日時。
struct EnrolledPassphrase: Sendable {
    let passphrase: Data
    let enteredAt: Date
}

/// Touch ID で保管庫を開くための、この Mac での登録。
/// パスフレーズを Secure Enclave の鍵で包み、ログインキーチェーンに置く。試験では閉包を差し替える。
struct Enrollments: Sendable {
    enum State: Equatable, Sendable {
        case none
        /// Touch ID で開ける。
        case ready
        /// 最後にパスフレーズを入力してから期限が過ぎた。パスフレーズで開くと ready に戻る。
        case expired
    }

    /// 最後にパスフレーズを入力してから、Touch ID で開ける期間。
    static let passphraseInterval: TimeInterval = 14 * 24 * 60 * 60

    /// 期限内かどうか。ちょうど期限の時刻と、未来の日時（時計が戻った）は期限切れとみなす。
    static func isFresh(_ enteredAt: Date, now: Date = Date()) -> Bool {
        let elapsed = now.timeIntervalSince(enteredAt)
        return elapsed >= 0 && elapsed < passphraseInterval
    }

    /// 登録したパスフレーズを最後に入力した日時。登録がなければ nil。読めなければ投げる。
    /// 項目の中身は読まないので、登録状態を表示してもキーチェーンの確認は出ない。
    let enteredAt: @MainActor @Sendable (EnrollmentTarget) throws -> Date?
    /// パスフレーズを包んで登録する。すでにあれば置き換える。enteredAt はパスフレーズを入力して確かめた日時。
    let enroll: @MainActor @Sendable (EnrollmentTarget, Data, Date) throws -> Void
    /// 登録を消す。もともと登録がなければ何もしない。消せなければ投げる。
    let remove: @MainActor @Sendable (EnrollmentTarget) throws -> Void
    /// 指紋で照合してパスフレーズを取り出す。reason はシステムのダイアログに出す文。
    let begin: @MainActor @Sendable (EnrollmentTarget, String) -> BiometricAttempt<EnrolledPassphrase>
}

extension Enrollments {
    /// 何も保存しない。試験の既定に使い、利用者のキーチェーンに触れない。
    static let none = Enrollments(
        enteredAt: { _ in nil },
        enroll: { _, _, _ in },
        remove: { _ in },
        begin: { _, _ in BiometricAttempt(result: Task { .failed(EnrollmentStore.unusable) }, cancel: {}) })

    static let keychain = Enrollments(
        enteredAt: { target in try EnrollmentStore.enteredAt(target.account) },
        enroll: { target, passphrase, enteredAt in
            let account = target.account
            try EnrollmentStore.save(try EnrollmentStore.seal(passphrase, account: account, enteredAt: enteredAt), account: account)
        },
        remove: { target in try EnrollmentStore.delete(target.account) },
        begin: { target, reason in
            let account = target.account
            // 失敗しても登録は消さない。個人用では、次にパスフレーズで開いたときに、更新するかを利用者にたずねる。
            // キーチェーンの確認を利用者が取り消したときは、取り消しとして扱う。
            return TouchID.attempt(other: { error in
                if case EnrollmentError.keychain(errSecUserCanceled) = error { return .cancelled }
                return .failed(EnrollmentStore.unusable)
            }) { context in
                let record = try EnrollmentStore.load(account)
                // 期限は、包んだときに認証した日時で判定する（属性の日時は表示用）。
                guard isFresh(record.passphraseEnteredAt) else { return .failed(EnrollmentStore.expired) }
                context.localizedReason = reason
                let passphrase = try EnrollmentStore.open(record, account: account, context: context)
                return .verified(EnrolledPassphrase(passphrase: passphrase, enteredAt: record.passphraseEnteredAt))
            }
        })
}

/// 登録の中身。SE 鍵、包んだパスフレーズ、最後にパスフレーズを入力した日時を、ひとつのキーチェーン項目に入れる。
struct EnrollmentRecord: Codable {
    var version = 1
    /// Secure Enclave の鍵の dataRepresentation。この Mac の Secure Enclave でしか使えない。
    var key: Data
    /// 包むときに使った一時鍵の公開鍵（X9.63）。包むたびに作り直す。
    var ephemeral: Data
    /// AES-GCM で包んだパスフレーズ（nonce、暗号文、タグをつなげたもの）。
    var sealed: Data
    var passphraseEnteredAt: Date
}

enum EnrollmentStore {
    static let service = "org.izawa.Kagitaba.touch-id"
    static let unusable = "Touch ID の登録を使えませんでした。保管庫のパスフレーズを入力してください。開いたあとで、登録を更新するかたずねます。"
    static let expired = "Touch ID の登録に使ったパスフレーズの入力から2週間経ちました。保管庫のパスフレーズを入力してください。開いたあとで、登録を更新するかたずねます。"
    static let staleVerification = "前回パスフレーズを入力してから2週間経ったので、登録できません。ロックしてパスフレーズで開き直してから、もう一度選んでください。"
    private static let info = Data("Kagitaba Touch ID enrollment v1".utf8)

    /// AES-GCM の追加認証データ。登録の識別子、形式のバージョン、パスフレーズを入力した日時を、長さ付きでつなぐ。
    private static func associatedData(account: String, version: Int, enteredAt: Date) -> Data {
        var data = Data()
        for field in [Data(account.utf8), Data(String(version).utf8), Data(String(enteredAt.timeIntervalSince1970.bitPattern).utf8)] {
            withUnsafeBytes(of: UInt32(field.count).bigEndian) { data.append(contentsOf: $0) }
            data.append(field)
        }
        return data
    }

    private static func wrappingKey(_ secret: SharedSecret) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: info, outputByteCount: 32)
    }

    /// 新しい SE 鍵を作り、パスフレーズを包む。作るときに指紋は求められない。
    static func seal(_ passphrase: Data, account: String, enteredAt: Date) throws -> EnrollmentRecord {
        let key = try TouchID.makeKey()
        return try seal(passphrase, to: key.publicKey, keyData: key.dataRepresentation, account: account, enteredAt: enteredAt)
    }

    /// 公開鍵に向けてパスフレーズを包む。試験では SE ではない P-256 鍵で使う。
    static func seal(_ passphrase: Data, to publicKey: P256.KeyAgreement.PublicKey, keyData: Data, account: String, enteredAt: Date) throws -> EnrollmentRecord {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let wrapping = wrappingKey(try ephemeral.sharedSecretFromKeyAgreement(with: publicKey))
        let record = EnrollmentRecord(key: keyData, ephemeral: ephemeral.publicKey.x963Representation, sealed: Data(), passphraseEnteredAt: enteredAt)
        let box = try AES.GCM.seal(passphrase, using: wrapping,
                                   authenticating: associatedData(account: account, version: record.version, enteredAt: enteredAt))
        var sealed = record
        sealed.sealed = box.combined!
        return sealed
    }

    /// 指紋で照合して SE 鍵を使い、パスフレーズを取り出す。
    static func open(_ record: EnrollmentRecord, account: String, context: LAContext) throws -> Data {
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: record.key, authenticationContext: context)
        return try open(record, account: account) { try key.sharedSecretFromKeyAgreement(with: $0) }
    }

    /// 鍵交換の方法を受け取って、パスフレーズを取り出す。試験では SE ではない P-256 鍵で使う。
    static func open(_ record: EnrollmentRecord, account: String, agree: (P256.KeyAgreement.PublicKey) throws -> SharedSecret) throws -> Data {
        let ephemeral = try P256.KeyAgreement.PublicKey(x963Representation: record.ephemeral)
        return try AES.GCM.open(AES.GCM.SealedBox(combined: record.sealed), using: wrappingKey(try agree(ephemeral)),
                                authenticating: associatedData(account: account, version: record.version, enteredAt: record.passphraseEnteredAt))
    }

    // 既定のキーチェーン（通常はログインキーチェーン。ファイル型）の汎用パスワード項目。作った Kagitaba の署名だけが確認なしで中身を読める。
    // kSecAttrAccessible は指定しない（ファイル型のキーチェーンには効かない。指紋の制限は SE 鍵にかけている）。
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    /// 属性に置いた、パスフレーズを入力した日時。中身を読まないので、キーチェーンの確認は出ない。
    /// 登録がなければ nil。読めない、または属性が壊れているときは投げる。
    static func enteredAt(_ account: String) throws -> Date? {
        var q = query(account)
        q[kSecReturnAttributes as String] = true
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw EnrollmentError.keychain(status) }
        guard let attributes = out as? [String: Any], let generic = attributes[kSecAttrGeneric as String] as? Data,
              let seconds = Double(String(decoding: generic, as: UTF8.self)) else { throw EnrollmentError.corrupt }
        return Date(timeIntervalSince1970: seconds)
    }

    static func load(_ account: String) throws -> EnrollmentRecord {
        var q = query(account)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data else { throw EnrollmentError.keychain(status) }
        return try PropertyListDecoder().decode(EnrollmentRecord.self, from: data)
    }

    /// 一致する項目をすべて消してから、新しい項目を足す。既存の項目は書き換えない。
    /// ほかのプロセスが先に置いた項目に書き込むと、そのアクセス制御のままパスフレーズを渡してしまうので、常に Kagitaba が作り手になる。
    /// 消せなければ足さずに投げる。消してから足すまでのあいだに同じ項目が置かれていれば、足せずに投げる。
    static func save(_ record: EnrollmentRecord, account: String) throws {
        var q = query(account)
        q[kSecValueData as String] = try PropertyListEncoder().encode(record)
        q[kSecAttrGeneric as String] = Data(String(record.passphraseEnteredAt.timeIntervalSince1970).utf8)
        q[kSecAttrLabel as String] = "Kagitaba Touch ID（\(URL(fileURLWithPath: account).lastPathComponent)）"
        try delete(account)
        let added = SecItemAdd(q as CFDictionary, nil)
        guard added == errSecSuccess else { throw EnrollmentError.keychain(added) }
    }

    /// 一致する項目をすべて消す（検索リストの複数のキーチェーンにあってもよい）。もともとなければ何もしない。消せなければ投げる。
    static func delete(_ account: String) throws {
        for _ in 0..<16 {
            let status = SecItemDelete(query(account) as CFDictionary)
            if status == errSecItemNotFound { return }
            guard status == errSecSuccess else { throw EnrollmentError.keychain(status) }
        }
        throw EnrollmentError.keychain(errSecDuplicateItem)
    }
}

enum EnrollmentError: Error {
    case keychain(OSStatus)
    case corrupt
}
