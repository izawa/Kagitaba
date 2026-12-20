import AppKit
import SwiftUI

/// 「自分の鍵を管理…」のウインドウの状態。鍵の作成と読み込み、控えの書き出し、公開鍵のコピーを行う。
/// 秘密鍵とパスフレーズは、処理のあいだだけ持ち、ここには残さない。
@MainActor
final class SharedKeysModel: ObservableObject {
    @Published private(set) var keys: [SharedKey] = []
    @Published private(set) var busy = false
    @Published var message: String?
    /// 公開鍵と一緒に渡す名札。秘密ではないので、この Mac に覚えておく。
    @Published var name: String { didSet { UserDefaults.standard.set(name, forKey: Self.nameKey) } }
    @Published var email: String { didSet { UserDefaults.standard.set(email, forKey: Self.emailKey) } }
    @Published var creating = false
    /// 読み込むファイルか、控えの書き出し先を選んだあと、パスフレーズを入力してもらうあいだ。
    @Published var importing: PassphrasePrompt?

    private static let nameKey = "SharedMemberName", emailKey = "SharedMemberEmail"
    private let store: SharedKeyStore
    weak var window: NSWindow?

    init(store: SharedKeyStore = SharedKeyStore()) {
        self.store = store
        name = UserDefaults.standard.string(forKey: Self.nameKey) ?? ""
        email = UserDefaults.standard.string(forKey: Self.emailKey) ?? ""
        refresh()
    }

    func refresh() {
        do { keys = try store.keys() } catch {
            keys = []
            message = error.localizedDescription
        }
    }

    /// 自動ロックと手動のロックで、入力中のパスフレーズを捨てる。開いているファイルのパネルも閉じる。
    func cancelInput() {
        creating = false
        importing = nil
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
            self?.importing = PassphrasePrompt(action: .importFile(url))
        }
    }

    /// パスフレーズの入力を受けて、読み込みか控えの書き出しを行う。
    func submit(_ password: String) {
        guard !busy, let prompt = importing, !password.isEmpty else { return }
        importing = nil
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
            self?.importing = PassphrasePrompt(action: .export(key, target))
        }
    }

    func copyMember(_ key: SharedKey) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(key.memberString(name: name, email: email), forType: .string)
        message = "公開鍵をコピーしました。担当者に送り、指紋を対面か通話で伝えてください。"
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

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("共有保管庫を開くための、自分の鍵です。鍵はこの Mac の中に、パスフレーズで暗号化して置かれます。")
                .fixedSize(horizontal: false, vertical: true)
            if model.keys.isEmpty {
                Text("鍵はまだありません。").foregroundStyle(.secondary)
            }
            ForEach(model.keys) { key in
                VStack(alignment: .leading, spacing: 6) {
                    Text("指紋 " + key.displayFingerprint).font(.callout.monospaced()).textSelection(.enabled)
                    Text(key.recipient).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    HStack {
                        Button("公開鍵をコピー") { model.copyMember(key) }.disabled(model.name.isEmpty)
                        Button("控えを書き出す…") { model.exportCopy(key) }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
            Form {
                TextField("名前", text: $model.name)
                TextField("メールアドレス", text: $model.email)
            }
            Text("「公開鍵をコピー」は、名前、メールアドレス、公開鍵を1行にしてコピーします。")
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
        .padding(24).frame(width: 520)
        .sheet(isPresented: $model.creating) { CreateKeyView(model: model) }
        .sheet(item: $model.importing) { prompt in PassphrasePromptView(model: model, prompt: prompt) }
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
            }
            SecureField("鍵のパスフレーズ", text: $password)
            HStack {
                Spacer()
                Button("キャンセル") { model.importing = nil }.keyboardShortcut(.cancelAction)
                Button(prompt.isExport ? "書き出す" : "読み込む") { model.submit(password) }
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
    }
    let id = UUID()
    let action: Action
    var isExport: Bool { if case .export = action { return true } else { return false } }
}
