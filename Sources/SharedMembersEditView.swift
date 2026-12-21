import SwiftUI

/// 「メンバーを変更…」。追加、削除、役割の変更、公開鍵の入れ替えを下書きにまとめ、確定すると新しい世代として保存する。
/// 公開鍵を名簿に入れるときは、本人と別の経路で fingerprint を照らし合わせたことを確かめる（docs/sharing.md の「鍵」）。
struct SharedMembersEditView: View {
    @ObservedObject var session: VaultSession
    let original: SharedRoster
    let me: String
    @State private var roster: SharedRoster
    /// 文字列を貼るシート。sheet(item:) で開き、開いた時点の対象をシートに渡す（sheet(isPresented:) では対象が古いまま開くことがある）。
    @State private var pasting: Pasting?
    @State private var stopped = false
    @State private var problem: String?
    /// 開いた直後に最初の名前の欄が選択され、そのまま入力で書き換わらないように、フォーカスを外して開く。
    @FocusState private var focused: String?

    init(session: VaultSession, roster: SharedRoster, me: String) {
        self.session = session
        original = roster
        self.me = me
        _roster = State(initialValue: roster)
    }

    private var before: [String: SharedRoster.Member] { Dictionary(uniqueKeysWithValues: original.members.map { ($0.id, $0) }) }
    private var otherEditors: Bool { original.members.contains { $0.isEditor && $0.id != me } }
    private var needsPause: Bool { roster.needsSavePause(from: original, me: me) }
    private var removing: Bool { original.members.contains { member in !roster.members.contains { $0.id == member.id } } }

    /// 変更の一覧。確定の前に見せる。
    private var changes: [String] {
        let after = Dictionary(uniqueKeysWithValues: roster.members.map { ($0.id, $0) })
        var lines: [String] = []
        for member in roster.members {
            guard let old = before[member.id] else { lines.append("追加　\(member.name)（\(role(member))）"); continue }
            if old.name != member.name || old.email != member.email { lines.append("名札　\(old.name) → \(member.name)（\(member.email)）") }
            if old.isEditor != member.isEditor { lines.append("役割　\(member.name)（\(role(old)) → \(role(member))）") }
            if old.recipient != member.recipient { lines.append("鍵　　\(member.name)（復号用の公開鍵）") }
            if old.isEditor && member.isEditor && old.signingKey != member.signingKey { lines.append("鍵　　\(member.name)（署名用の公開鍵）") }
        }
        for old in original.members where after[old.id] == nil { lines.append("削除　\(old.name)（\(role(old))）") }
        return lines
    }

    private func role(_ member: SharedRoster.Member) -> String { member.isEditor ? "編集者" : "閲覧者" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("メンバーを変更").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(roster.members) { member in row(member) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.scrollIndicators(.visible).frame(maxHeight: 240)
            Button("メンバーを足す…") { pasting = .add }
            let changes = changes
            if !changes.isEmpty {
                Text("変更の内容").bold()
                Text(changes.joined(separator: "\n")).font(.callout.monospaced()).fixedSize(horizontal: false, vertical: true)
                let editors = roster.members.filter(\.isEditor).count
                Text("変更のあとは、編集者\(editors)人、閲覧者\(roster.members.count - editors)人になります。").font(.callout)
                if editors == 1, let warning = SharedVaultError.soleEditor.errorDescription { Text(warning).font(.callout) }
                if removing {
                    Text("外したメンバーは、外す前に控えた保管庫を開けます。Dropbox の共有を取り消し、共有していたサービスのパスワードを変えてください。")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                if otherEditors { pauseNotice }
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("キャンセル") { session.endSharedOperation() }.keyboardShortcut(.cancelAction)
                Button("確定して保存") { problem = session.commitRoster(roster) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(changes.isEmpty || (needsPause && !stopped) || session.busy)
            }
        }
        .padding(24).frame(width: 600)
        .onAppear { DispatchQueue.main.async { focused = nil } }
        // 取り消す権限の種類（読む、署名する）が変わったら、警告の文も変わるので、確かめ直してもらう。
        .onChange(of: roster.revocation(from: original)) { stopped = false }
        .sheet(item: $pasting) { pasting in
            InvitationView(member: pasting.target.flatMap { id in roster.members.first { $0.id == id } }) { invitation, name, email, editor in
                self.pasting = nil
                apply(invitation, target: pasting.target, name: name, email: email, editor: editor)
            } cancel: { self.pasting = nil }
        }
    }

    /// ほかの編集者が同期の前に古い名簿で保存したときに起きること。権限を取り消すときだけ、保存を止めてもらったかを確かめる。
    @ViewBuilder private var pauseNotice: some View {
        let revocation = roster.revocation(from: original)
        Group {
            if revocation.isEmpty {
                Text("ほかの編集者は保存を続けられます。同時に保存すると、名簿の変更か項目の編集を入れ直すことがあります。")
            }
            if revocation.reading {
                Text("同期が終わる前にほかの編集者が保存すると、外したメンバーや古い鍵を持つ人が、新しく保存した内容を読めることがあります。")
            }
            if revocation.signing {
                Text("同期が終わる前にほかの編集者が保存すると、取り消した署名用の鍵で保存できるファイルが残ることがあります。")
            }
        }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if !revocation.isEmpty {
            Toggle("ほかの編集者に保存を止めてもらい、同期が終わったことを確かめた", isOn: $stopped)
        }
    }

    private func row(_ member: SharedRoster.Member) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                TextField("名前", text: binding(member.id, \.name)).frame(width: 180)
                    .focused($focused, equals: "name:" + member.id)
                TextField("メールアドレス", text: binding(member.id, \.email))
                    .focused($focused, equals: "email:" + member.id)
                Text(role(member) + (member.id == me ? "・あなた" : "")).font(.callout)
            }.textFieldStyle(.roundedBorder)
            Text("復号用の fingerprint " + SharedKey(recipient: member.recipient).displayFingerprint)
                .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            if let key = member.signingKey {
                Text("署名用の fingerprint " + SharedSigner.displayFingerprint(key))
                    .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }
            HStack {
                Button("鍵を入れ替える…") { pasting = .replace(member.id) }
                if member.id != me {
                    if member.isEditor { Button("閲覧者にする") { update(member.id) { $0.signingKey = nil } } }
                    Button("外す") { roster.remove(id: member.id) }
                }
            }.controlSize(.small)
        }
    }

    private func binding(_ id: String, _ path: WritableKeyPath<SharedRoster.Member, String>) -> Binding<String> {
        Binding(get: { roster.members.first { $0.id == id }?[keyPath: path] ?? "" },
                set: { value in update(id) { $0[keyPath: path] = value } })
    }

    private func update(_ id: String, _ change: (inout SharedRoster.Member) -> Void) {
        guard let index = roster.members.firstIndex(where: { $0.id == id }) else { return }
        change(&roster.members[index])
    }

    private func apply(_ invitation: SharedMemberInvitation, target: String?, name: String, email: String, editor: Bool) {
        problem = nil
        let key = editor ? invitation.signingKey : nil
        if let target {
            update(target) {
                $0.recipient = invitation.recipient
                $0.signingKey = key
            }
        } else {
            _ = roster.add(name: name, email: email, recipient: invitation.recipient, signingKey: key)
        }
    }
}

/// 貼るシートの用途。メンバーの追加か、指定したメンバーの鍵の入れ替え。
private enum Pasting: Identifiable {
    case add
    case replace(String)

    var target: String? { if case .replace(let id) = self { return id } else { return nil } }
    var id: String { target.map { "replace:" + $0 } ?? "add" }
}

/// メンバーの文字列を貼り、fingerprint を本人と照らし合わせる。member を渡すと、そのメンバーの鍵の入れ替えになる。
private struct InvitationView: View {
    let member: SharedRoster.Member?
    let done: (SharedMemberInvitation, String, String, Bool) -> Void
    let cancel: () -> Void
    @State private var text = ""
    @State private var name = ""
    @State private var email = ""
    @State private var editor = false
    /// fingerprint を照らし合わせた公開鍵。照らし合わせたときと今の鍵が同じときだけ、確かめたものとして扱う。
    @State private var checkedRecipient: String?
    @State private var checkedSigning: Data?

    private var parsed: Result<SharedMemberInvitation, Error>? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Result { try SharedMemberInvitation.parse(text) }
    }

    private func checked<T: Equatable>(_ stored: Binding<T?>, _ value: T) -> Binding<Bool> {
        Binding(get: { stored.wrappedValue == value }, set: { stored.wrappedValue = $0 ? value : nil })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(member.map { "\($0.name) の鍵を入れ替える" } ?? "メンバーを足す").font(.headline)
            Text("本人から受け取った文字列（「自分の鍵を管理…」でコピーしたもの）を貼ってください。")
                .fixedSize(horizontal: false, vertical: true)
            TextField("メンバーの文字列", text: $text, axis: .vertical).lineLimit(3...5)
                .onChange(of: text) { _ in checkedRecipient = nil; checkedSigning = nil; editor = member?.isEditor ?? false; prefill() }
            switch parsed {
            case .failure(let error)?:
                Text(error.localizedDescription).font(.callout).foregroundStyle(.red)
            case .success(let invitation)?:
                if member == nil {
                    Form {
                        TextField("名前", text: $name)
                        TextField("メールアドレス", text: $email)
                    }
                }
                Text("本人の「自分の鍵を管理…」に出る fingerprint と、対面か通話で照らし合わせてください。").font(.callout)
                Text("復号用の fingerprint " + SharedKey(recipient: invitation.recipient).displayFingerprint).font(.callout.monospaced()).textSelection(.enabled)
                Toggle("復号用の fingerprint が本人の表示と一致した", isOn: checked($checkedRecipient, invitation.recipient))
                if let key = invitation.signingKey {
                    Text("署名用の fingerprint " + SharedSigner.displayFingerprint(key)).font(.callout.monospaced()).textSelection(.enabled)
                    Toggle("編集者にする", isOn: $editor)
                    if editor { Toggle("署名用の fingerprint が本人の表示と一致した", isOn: checked($checkedSigning, key)) }
                } else if member?.isEditor == true {
                    Text("この文字列には署名用の公開鍵がないので、入れ替えると閲覧者になります。").font(.callout)
                }
            case nil:
                EmptyView()
            }
            HStack {
                Spacer()
                Button("キャンセル", action: cancel).keyboardShortcut(.cancelAction)
                Button(member == nil ? "名簿に足す" : "入れ替える") {
                    if ready, case .success(let invitation)? = parsed { done(invitation, name, email, editor && invitation.signingKey != nil) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!ready)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(24).frame(width: 560)
        .onAppear { editor = member?.isEditor ?? false }
    }

    private var ready: Bool {
        guard case .success(let invitation)? = parsed, checkedRecipient == invitation.recipient,
              !(editor && invitation.signingKey != nil) || checkedSigning == invitation.signingKey else { return false }
        return member != nil || !name.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// 文字列に名前とメールアドレスがあれば、入力欄に入れる。
    private func prefill() {
        guard member == nil, case .success(let invitation)? = parsed else { return }
        if let value = invitation.name { name = value }
        if let value = invitation.email { email = value }
    }
}
