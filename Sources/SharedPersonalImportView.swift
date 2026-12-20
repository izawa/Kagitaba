import SwiftUI

/// 「個人用の保管庫から取り込む…」。個人用の保管庫をパスフレーズで開き、項目と添付を選んで、今の名簿で新しい世代として保存する。
/// 添付は、項目を選んでも自動では選ばない（個人用の添付には、ほかのメンバーに渡すつもりのないものがありうるため）。
struct SharedPersonalImportView: View {
    @ObservedObject var session: VaultSession
    @State private var password = ""
    /// 選んだ項目の行番号と、選んだ添付の行番号。
    @State private var items: Set<Int> = []
    @State private var attachments: Set<Int> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("個人用の保管庫から取り込む").font(.headline)
            if let source = session.personalSource {
                Text("「\(source.url.lastPathComponent)」から取り込む項目と添付を選んでください。選んだ項目のパスワード、ノート、追加した欄、詳細 JSON と、選んだ添付が、今のメンバー全員に共有されます。個人用の保管庫は変わりません。確かめていないウェブサイトと、1Password から移したときの記録は取り込まれません。")
                    .fixedSize(horizontal: false, vertical: true)
                List(source.document.entries) { entry in
                    row(entry, in: source.document)
                }.scrollIndicators(.visible).frame(height: 300).disabled(session.busy)
            } else {
                Text("取り込み元の個人用の保管庫を選び、その保管庫のパスフレーズを入力してください。Touch ID の登録は使いません。")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("保管庫を選ぶ…") { session.choosePersonalImport() }.disabled(session.busy)
                    Text(session.personalImportURL?.lastPathComponent ?? "選んでいません").foregroundStyle(.secondary)
                }
                if session.personalImportURL != nil {
                    SecureField("個人用の保管庫のパスフレーズ", text: $password)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(open)
                }
            }
            if let problem = session.importProblem { Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("キャンセル") { session.endSharedOperation() }.keyboardShortcut(.cancelAction)
                if session.personalSource == nil {
                    Button("開く", action: open)
                        .keyboardShortcut(.defaultAction).disabled(session.personalImportURL == nil || password.isEmpty || session.busy)
                } else {
                    Button("取り込んで保存") {
                        guard let document = session.personalSource?.document else { return }
                        session.importFromPersonal(items.sorted().map { row in
                            ImportSelection(itemRow: row, attachmentRows: attachments.intersection(rows(of: row, in: document)))
                        })
                    }
                    .keyboardShortcut(.defaultAction).disabled(items.isEmpty || session.busy)
                }
            }
        }
        .padding(24).frame(width: 600)
        .onChange(of: session.personalSource?.id) { _ in items = []; attachments = [] }
        // 選び直したら、前の保管庫のパスフレーズで開かない。
        .onChange(of: session.personalImportURL) { _ in password = "" }
        .onDisappear { password = "" }
    }

    private func open() {
        guard !password.isEmpty else { return }
        session.loadPersonalImport(password)
        password = ""
    }

    @ViewBuilder
    private func row(_ entry: Entry, in document: VaultDocument) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let reason = entry.personalImportBlockReason {
                Text(entry.title).foregroundStyle(.secondary)
                Text(reason).font(.caption).foregroundStyle(.secondary)
            } else {
                Toggle(entry.title + (entry.deleted ? "（ゴミ箱）" : ""), isOn: toggle($items, entry.id) { if !$0 { attachments.subtract(rows(of: entry.id, in: document)) } })
                if items.contains(entry.id) {
                    ForEach(document.linkedAttachments[entry.id] ?? [], id: \.id) { file in
                        if file.source == .vault {
                            Toggle("添付　\(file.name)", isOn: toggle($attachments, file.id)).padding(.leading, 20)
                        } else {
                            Text("添付　\(file.name)（1Password から移した添付は取り込めません）").font(.caption).foregroundStyle(.secondary).padding(.leading, 20)
                        }
                    }
                }
            }
        }
    }

    private func rows(of item: Int, in document: VaultDocument) -> Set<Int> {
        Set((document.linkedAttachments[item] ?? []).map(\.id))
    }

    private func toggle(_ set: Binding<Set<Int>>, _ id: Int, changed: @escaping (Bool) -> Void = { _ in }) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(id) },
                set: { on in
                    if on { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) }
                    changed(on)
                })
    }
}
