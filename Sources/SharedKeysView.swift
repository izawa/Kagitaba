import AppKit
import SwiftUI

/// 「自分の鍵を管理…」のウインドウの状態。鍵の作成と読み込み、控えの書き出し、公開鍵のコピーを行う。
/// 秘密鍵とパスフレーズは、処理のあいだだけ持ち、ここには残さない。
@MainActor
final class SharedKeysModel: ObservableObject {
    @Published private(set) var keys: [SharedKey] = []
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
    let signingAvailable: Bool
    weak var window: NSWindow?

    init(store: SharedKeyStore, signing: SharedSigningStore) {
        self.store = store
        self.signing = signing
        signingAvailable = signing.available()
        name = UserDefaults.standard.string(forKey: Self.nameKey) ?? ""
        email = UserDefaults.standard.string(forKey: Self.emailKey) ?? ""
        refresh()
    }

    func refresh() {
        do { keys = try store.keys() } catch {
            keys = []
            message = error.localizedDescription
        }
        var results: [SharedKey: Result<Data, Error>] = [:]
        for key in keys {
            do {
                if let signer = try signing.load(key) { results[key] = .success(signer.publicKey) }
            } catch { results[key] = .failure(error) }
        }
        signingKeys = results
    }

    /// 自動ロックと手動のロックで、入力中のパスフレーズを捨てる。開いているファイルのパネルも閉じる。
    func cancelInput() {
        creating = false
        passphrasePrompt = nil
        guard let sheet = window?.attachedSheet else { return }
        if let panel = sheet as? NSSavePanel { panel.cancel(nil) } else { window?.endSheet(sheet, returnCode: .cancel) }
    }

    func create(_ password: String, confirmation: String) {
        guard !busy, VaultSession.newPassphraseProblem(password, confirmation: confirmation) == nil else { return }
        creating = false
        run { store in
            let (_, synced) = try store.create(passphrase: Data(password.utf8))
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
            ? "公開鍵をコピーしました。担当者に送り、指紋を対面か通話で伝えてください。"
            : "編集者用の文字列をコピーしました。担当者に送り、復号用と署名用の両方の指紋を対面か通話で伝えてください。"
    }

    private nonisolated static func synced(_ synced: Bool, _ done: String) -> String {
        synced ? done : done + "ただし、ディスクとの同期に失敗しました。Mac を再起動する前に、鍵の一覧と控えを確かめてください。"
    }

    /// work を裏で実行し、返した文面か、失敗の理由を表示する。
    private func run(_ work: @escaping @Sendable (SharedKeyStore) throws -> String) {
        busy = true
        Task {
            defer { busy = false }
            do {
                message = try await Task.detached(priority: .userInitiated) { [store] in try work(store) }.value
            } catch { message = error.localizedDescription }
            refresh()
        }
    }
}

struct SharedKeysView: View {
    @ObservedObject var model: SharedKeysModel

    private func keyRow(_ key: SharedKey) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("復号用の指紋 " + key.displayFingerprint).font(.callout.monospaced()).textSelection(.enabled)
            Text(key.recipient).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            HStack {
                Button("公開鍵をコピー") { model.copyMember(key) }.disabled(model.name.isEmpty)
                Button("控えを書き出す…") { model.exportCopy(key) }
            }
            Divider()
            switch model.signingKeys[key] {
            case .success(let publicKey):
                Text("署名用の指紋 " + SharedSigner.displayFingerprint(publicKey))
                    .font(.callout.monospaced()).textSelection(.enabled)
                Button("編集者として参加するための文字列をコピー") {
                    model.copyMember(key, signingKey: publicKey)
                }
                .disabled(model.name.isEmpty)
            case .failure(let error):
                Text(error.localizedDescription).font(.callout)
            case nil:
                Button("署名用の鍵を作る…") {
                    model.passphrasePrompt = PassphrasePrompt(action: .createSigningKey(key))
                }
                .disabled(!model.signingAvailable)
                if !model.signingAvailable {
                    Text(SharedSigningError.unavailable.localizedDescription).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .disabled(model.busy)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("共有保管庫を開くための復号用の鍵は、パスフレーズで暗号化されます。編集者は、この Mac で署名用の鍵も作ってください。")
                .fixedSize(horizontal: false, vertical: true)
            if model.keys.isEmpty {
                Text("鍵はまだありません。").foregroundStyle(.secondary)
            } else if model.keys.count == 1, let key = model.keys.first {
                keyRow(key)
            } else {
                ScrollView {
                    VStack { ForEach(model.keys) { key in keyRow(key) } }
                }
                .frame(height: 320)
            }
            Form {
                TextField("名前", text: $model.name)
                TextField("メールアドレス", text: $model.email)
            }
            Text("閲覧者として参加するには「公開鍵をコピー」を押してください。名前、メールアドレス、復号用の公開鍵がコピーされます。編集者用の文字列には署名用の公開鍵も含まれます。")
                .font(.callout).foregroundStyle(.secondary)
            if let message = model.message {
                Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("鍵のファイルを読み込む…") { model.chooseImport() }
                Button("鍵を作る…") { model.creating = true }
            }
            .disabled(model.busy)
        }
        .textFieldStyle(.roundedBorder)
        .padding(24).frame(width: 660)
        .sheet(isPresented: $model.creating) { CreateKeyView(model: model) }
        .sheet(item: $model.passphrasePrompt) { prompt in PassphrasePromptView(model: model, prompt: prompt) }
    }
}

private struct CreateKeyView: View {
    @ObservedObject var model: SharedKeysModel
    @State private var password = ""
    @State private var confirmation = ""

    var body: some View {
        let problem = VaultSession.newPassphraseProblem(password, confirmation: confirmation)
        VStack(alignment: .leading, spacing: 14) {
            Text("鍵を作る").font(.headline)
            Text("鍵を暗号化するパスフレーズを決めてください。共有保管庫を開くたびに入力します。忘れると、共有保管庫を開けなくなります。")
                .fixedSize(horizontal: false, vertical: true)
            NewPassphraseFields(password: $password, confirmation: $confirmation, problem: problem)
            HStack {
                Spacer()
                Button("キャンセル") { model.creating = false }.keyboardShortcut(.cancelAction)
                Button("作る") { model.create(password, confirmation: confirmation) }
                    .keyboardShortcut(.defaultAction).disabled(problem != nil)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(24).frame(width: 440)
        .onDisappear { password = ""; confirmation = "" }
    }
}

private struct PassphrasePromptView: View {
    @ObservedObject var model: SharedKeysModel
    let prompt: PassphrasePrompt
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch prompt.action {
            case .importFile(let url):
                Text("鍵のファイルを読み込む").font(.headline)
                Text("「\(url.lastPathComponent)」のパスフレーズを入力してください。").fixedSize(horizontal: false, vertical: true)
            case .export:
                Text("鍵の控えを書き出す").font(.headline)
                Text("鍵のパスフレーズを入力してください。控えをこのパスフレーズで開けることを確かめてから書き出します。")
                    .fixedSize(horizontal: false, vertical: true)
            case .createSigningKey(let key):
                Text("署名用の鍵を作る").font(.headline)
                Text("指紋が \(key.fingerprint.prefix(8)) で始まる復号用の鍵のパスフレーズを入力してください。署名用の鍵を使えるのは、この Mac だけです。復号用の鍵の控えには含まれません。")
                    .fixedSize(horizontal: false, vertical: true)
            }
            SecureField("鍵のパスフレーズ", text: $password)
            HStack {
                Spacer()
                Button("キャンセル") { model.passphrasePrompt = nil }.keyboardShortcut(.cancelAction)
                Button(prompt.buttonTitle) { model.submit(password) }
                    .keyboardShortcut(.defaultAction).disabled(password.isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(24).frame(width: 440)
        .onDisappear { password = "" }
    }
}

/// パスフレーズを入力してもらう操作。シートの表示に使う。
struct PassphrasePrompt: Identifiable {
    enum Action {
        case importFile(URL)
        case export(SharedKey, URL)
        case createSigningKey(SharedKey)
    }
    let id = UUID()
    let action: Action
    var buttonTitle: String {
        switch action {
        case .importFile: return "読み込む"
        case .export: return "書き出す"
        case .createSigningKey: return "作る"
        }
    }
}
