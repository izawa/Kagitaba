import AppKit
import SwiftUI

struct SharedKeysView: View {
    @ObservedObject var model: SharedKeysModel

    private func touchIDRow(_ key: SharedKey, status: SharedKeysModel.EnrollmentStatus) -> some View {
        HStack {
            Group {
                switch status {
                case .unregistered:
                    Text("Touch ID は未登録です。")
                case .registered(let expiresAt):
                    Text("Touch ID は登録済みです。期限は\(expiresAt.formatted(date: .numeric, time: .shortened))です。")
                case .expired:
                    Text("Touch ID の登録は期限切れです。")
                case .unreadable:
                    Text("Touch ID の登録を読めません。")
                }
            }
            .font(.callout)
            Spacer()
            Button(status == .unregistered ? "Touch ID に登録…" : "登録を更新…") {
                model.passphrasePrompt = PassphrasePrompt(action: .enroll(key))
            }
            .disabled(!model.touchIDAvailable)
            if status != .unregistered {
                Button("登録を解除") { model.removeEnrollment(key) }
            }
        }
    }

    private func keyRow(_ key: SharedKey) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(key.kind.keyName).bold()
            Text("復号用の fingerprint " + key.displayFingerprint).font(.callout.monospaced()).textSelection(.enabled)
            // 量子耐性の公開鍵は約2,000文字あるので表示しない。「公開鍵をコピー」で全文を渡せる。
            if key.kind == .x25519 {
                Text(key.recipient).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }
            HStack {
                Button("公開鍵をコピー") { model.copyMember(key) }.disabled(model.name.isEmpty)
                Button("控えを書き出す…") { model.exportCopy(key) }
            }
            if let status = model.enrollmentStatus[key] {
                touchIDRow(key, status: status)
            }
            Divider()
            switch model.signingKeys[key] {
            case .success(let publicKey):
                Text("署名用の fingerprint " + SharedSigner.displayFingerprint(publicKey))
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
            if model.keys.isEmpty && model.unlistedFiles.isEmpty {
                Text("鍵はまだありません。").foregroundStyle(.secondary)
            } else if model.keys.isEmpty {
                EmptyView()
            } else if model.keys.count == 1, let key = model.keys.first {
                keyRow(key)
            } else {
                ScrollView {
                    VStack { ForEach(model.keys) { key in keyRow(key) } }
                }
                .scrollIndicators(.visible)
                .frame(height: 320)
            }
            if !model.unlistedFiles.isEmpty {
                Text("次の鍵のファイルは、公開鍵のファイル（.pub）が欠けているか壊れているため、一覧に出せません。「鍵のファイルを読み込む…」で、このファイルか控えを読み込み直してください。\n"
                     + model.unlistedFiles.joined(separator: "\n"))
                    .font(.callout).textSelection(.enabled).lineLimit(8).fixedSize(horizontal: false, vertical: true)
            }
            Form {
                TextField("名前", text: $model.name)
                TextField("メールアドレス", text: $model.email)
            }
            Text("閲覧者として参加するには「公開鍵をコピー」を押してください。名前、メールアドレス、復号用の公開鍵がコピーされます。編集者用の文字列には署名用の公開鍵も含まれます。名前とメールアドレスは、この Mac に1組だけ保存され、どの鍵の文字列にも使われます。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
    @State private var kind = SharedKeyKind.postQuantum
    @State private var password = ""
    @State private var confirmation = ""

    var body: some View {
        let problem = VaultSession.newPassphraseProblem(password, confirmation: confirmation)
        VStack(alignment: .leading, spacing: 14) {
            Text("鍵を作る").font(.headline)
            Picker("鍵の種類", selection: $kind) {
                Text("量子耐性（推奨）").tag(SharedKeyKind.postQuantum)
                Text("X25519").tag(SharedKeyKind.x25519)
            }
            Text("X25519 は、X25519 の鍵を使っている共有保管庫に加わるときだけ選んでください。どちらを使っているかは、担当者に確かめてください。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("鍵を暗号化するパスフレーズを決めてください。Touch ID に登録しても、2週間ごとに入力が必要です。忘れると、共有保管庫を開けなくなります。")
                .fixedSize(horizontal: false, vertical: true)
            NewPassphraseFields(password: $password, confirmation: $confirmation, problem: problem)
            HStack {
                Spacer()
                Button("キャンセル") { model.creating = false }.keyboardShortcut(.cancelAction)
                Button("作る") { model.create(kind, password, confirmation: confirmation) }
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
                Text("fingerprint が \(key.fingerprint.prefix(8)) で始まる復号用の鍵のパスフレーズを入力してください。署名用の鍵を使えるのは、この Mac だけです。復号用の鍵の控えには含まれません。")
                    .fixedSize(horizontal: false, vertical: true)
            case .enroll(let key):
                Text("Touch ID に登録する").font(.headline)
                Text("fingerprint が \(key.fingerprint.prefix(8)) で始まる復号用の鍵のパスフレーズを入力してください。")
                    .fixedSize(horizontal: false, vertical: true)
                Text("この Mac の指紋で、この鍵を使う共有保管庫を開けるようになります。2週間ごとにパスフレーズの入力が必要です。")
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
