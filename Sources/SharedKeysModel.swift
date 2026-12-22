import AppKit
import Combine

/// 「自分の鍵を管理…」のウインドウの状態。
/// 秘密鍵とパスフレーズは、処理のあいだだけ持ち、ここには残さない。
@MainActor
final class SharedKeysModel: ObservableObject {
    enum EnrollmentStatus: Equatable {
        case unregistered
        case registered(expiresAt: Date)
        case expired
        case unreadable
    }

    private enum RegistrationError: LocalizedError {
        case verification, unavailable, save

        var errorDescription: String? {
            switch self {
            case .verification: return "鍵を確認できませんでした。鍵のファイルとパスフレーズを確かめてください。"
            case .unavailable: return "この Mac では Touch ID を使えません。"
            case .save: return "Touch ID の登録を作れませんでした。"
            }
        }
    }

    @Published private(set) var keys: [SharedKey] = []
    /// 公開鍵のファイルが欠けていて、一覧に出せない鍵のファイルの名前。
    @Published private(set) var unlistedFiles: [String] = []
    @Published private(set) var enrollmentStatus: [SharedKey: EnrollmentStatus] = [:]
    /// 署名用の公開鍵だけを残す。読み込みに失敗した鍵には、作成ボタンの代わりに理由を表示する。
    @Published private(set) var signingKeys: [SharedKey: Result<Data, Error>] = [:]
    @Published private(set) var busy = false
    @Published var message: String?
    /// 公開鍵と一緒に渡す名札。秘密ではないので、この Mac に覚えておく。
    @Published var name: String { didSet { UserDefaults.standard.set(name, forKey: Self.nameKey) } }
    @Published var email: String { didSet { UserDefaults.standard.set(email, forKey: Self.emailKey) } }
    @Published var creating = false
    /// パスフレーズの入力が必要な操作を保持する。
    @Published var passphrasePrompt: PassphrasePrompt?

    private static let nameKey = "SharedMemberName", emailKey = "SharedMemberEmail"
    private let store: SharedKeyStore
    private let signing: SharedSigningStore
    private let enrollments: Enrollments
    private let biometrics: Biometrics
    private var enrollmentTask: Task<Void, Never>?
    var touchIDAvailable: Bool { biometrics.available() }
    let signingAvailable: Bool
    weak var window: NSWindow?

    init(store: SharedKeyStore, signing: SharedSigningStore, enrollments: Enrollments = .none, biometrics: Biometrics = .touchID) {
        self.store = store
        self.signing = signing
        self.enrollments = enrollments
        self.biometrics = biometrics
        signingAvailable = signing.available()
        name = UserDefaults.standard.string(forKey: Self.nameKey) ?? ""
        email = UserDefaults.standard.string(forKey: Self.emailKey) ?? ""
        refresh()
    }

    func refresh() {
        do {
            keys = try store.keys()
            unlistedFiles = try store.unlistedFiles()
        } catch {
            keys = []
            unlistedFiles = []
            message = error.localizedDescription
        }
        var results: [SharedKey: Result<Data, Error>] = [:]
        var statuses: [SharedKey: EnrollmentStatus] = [:]
        for key in keys {
            do {
                if let enteredAt = try enrollments.enteredAt(.sharedKey(key)) {
                    statuses[key] = Enrollments.isFresh(enteredAt)
                        ? .registered(expiresAt: enteredAt.addingTimeInterval(Enrollments.passphraseInterval)) : .expired
                } else {
                    statuses[key] = .unregistered
                }
            } catch { statuses[key] = .unreadable }
            do {
                if let signer = try signing.load(key) { results[key] = .success(signer.publicKey) }
            } catch { results[key] = .failure(error) }
        }
        signingKeys = results
        enrollmentStatus = statuses
    }

    func removeEnrollment(_ key: SharedKey) {
        guard !busy else { return }
        do {
            try enrollments.remove(.sharedKey(key))
            message = "Touch ID の登録を解除しました。"
        } catch { message = "Touch ID の登録を解除できませんでした。" }
        refresh()
    }

    /// 自動ロックと手動のロックで、入力中のパスフレーズを捨てる。開いているファイルのパネルも閉じる。
    func cancelInput() {
        // 鍵の確認中にロックされたら、確認が済んでも登録しない。
        enrollmentTask?.cancel()
        creating = false
        passphrasePrompt = nil
        guard let sheet = window?.attachedSheet else { return }
        if let panel = sheet as? NSSavePanel { panel.cancel(nil) } else { window?.endSheet(sheet, returnCode: .cancel) }
    }

    func create(_ kind: SharedKeyKind, _ password: String, confirmation: String) {
        guard !busy, VaultSession.newPassphraseProblem(password, confirmation: confirmation) == nil else { return }
        creating = false
        run { store in
            let (_, synced) = try store.create(kind, passphrase: Data(password.utf8))
            return Self.synced(synced, "鍵を作りました。「控えを書き出す…」で、この Mac の外に控えを取ってください。")
        }
    }

    func chooseImport() {
        guard !busy, let window else { return }
        let panel = NSOpenPanel()
        panel.title = "鍵のファイルを読み込む"
        panel.message = "控えに書き出した鍵のファイルか、age-keygen の出力を age -p で暗号化したファイル（-a を付けない形）を選んでください。"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.passphrasePrompt = PassphrasePrompt(action: .importFile(url))
        }
    }

    /// パスフレーズを使う操作は、入力が済んでから実行する。
    func submit(_ password: String) {
        guard !busy, let prompt = passphrasePrompt, !password.isEmpty else { return }
        passphrasePrompt = nil
        let secret = Data(password.utf8)
        switch prompt.action {
        case .importFile(let url):
            run { store in
                let (_, added, synced) = try store.importFile(try VaultFile.read(url), passphrase: secret)
                return added ? Self.synced(synced, "鍵を読み込みました。") : "この鍵は、すでに読み込んであります。"
            }
        case .export(let key, let target):
            run { store in
                try store.exportCopy(of: key, to: target, passphrase: secret)
                return "控えを書き出しました。パスフレーズで開けることも確かめました。"
            }
        case .createSigningKey(let key):
            run { [signing] store in
                _ = try store.identity(of: key, passphrase: secret)
                _ = try signing.create(key)
                return "署名用の鍵を作りました。この鍵を使えるのは、この Mac だけです。"
            }
        case .enroll(let key):
            guard touchIDAvailable else { message = RegistrationError.unavailable.localizedDescription; return }
            let enteredAt = Date()
            enrollmentTask = run { store in
                do { _ = try store.identity(of: key, passphrase: secret) }
                catch { throw RegistrationError.verification }
                return "この鍵のパスフレーズを Touch ID に登録しました。"
            } onSuccess: { [enrollments, biometrics] in
                guard biometrics.available() else { throw RegistrationError.unavailable }
                do { try enrollments.enroll(.sharedKey(key), secret, enteredAt) }
                catch { throw RegistrationError.save }
            }
        }
    }

    /// 書き出す場所を選んでもらい、そのあとパスフレーズを入力してもらう。
    func exportCopy(_ key: SharedKey) {
        guard !busy, let window else { return }
        let panel = NSSavePanel()
        panel.title = "鍵の控えを書き出す"
        panel.message = "USB メモリなど、この Mac の外に置いてください。パスフレーズを忘れると、控えも開けません。"
        panel.nameFieldStringValue = "Kagitaba の鍵 \(key.fingerprint.prefix(8)).age"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let target = panel.url else { return }
            self?.passphrasePrompt = PassphrasePrompt(action: .export(key, target))
        }
    }

    func copyMember(_ key: SharedKey, signingKey: Data? = nil) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(key.memberString(name: name, email: email, signingKey: signingKey), forType: .string)
        message = signingKey == nil
            ? "公開鍵をコピーしました。担当者に送り、fingerprint を対面か通話で伝えてください。"
            : "編集者用の文字列をコピーしました。担当者に送り、復号用と署名用の両方の fingerprint を対面か通話で伝えてください。"
    }

    private nonisolated static func synced(_ synced: Bool, _ done: String) -> String {
        synced ? done : done + "ただし、ディスクとの同期に失敗しました。Mac を再起動する前に、鍵の一覧と控えを確かめてください。"
    }

    /// work を裏で実行し、成功したときだけメインスレッドで onSuccess を実行する。
    @discardableResult
    private func run(_ work: @escaping @Sendable (SharedKeyStore) throws -> String,
                     onSuccess: @escaping @MainActor () throws -> Void = {}) -> Task<Void, Never> {
        busy = true
        return Task {
            defer { enrollmentTask = nil; busy = false }
            do {
                let done = try await Task.detached(priority: .userInitiated) { [store] in try work(store) }.value
                guard !Task.isCancelled else { return }
                try onSuccess()
                message = done
            } catch {
                // 鍵のパスフレーズの誤りは、アーカイブ用の文言ではなく鍵の文言で知らせる。
                if case VaultError.unlock = error { message = RegistrationError.verification.localizedDescription }
                else { message = error.localizedDescription }
            }
            refresh()
        }
    }
}

/// パスフレーズを入力してもらう操作。シートの表示に使う。
struct PassphrasePrompt: Identifiable {
    enum Action {
        case importFile(URL)
        case export(SharedKey, URL)
        case createSigningKey(SharedKey)
        case enroll(SharedKey)
    }
    let id = UUID()
    let action: Action
    var buttonTitle: String {
        switch action {
        case .importFile: return "読み込む"
        case .export: return "書き出す"
        case .createSigningKey: return "作る"
        case .enroll: return "登録する"
        }
    }
}
