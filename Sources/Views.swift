import SwiftUI

private let accent = Color(red: 0.12, green: 0.44, blue: 0.39)

struct VaultView: View {
    @ObservedObject var session: VaultSession
    @State private var password = ""
    /// 解除欄に最後に入力したときの session.lockRequests。ロック要求より前の入力は送信しない。
    @State private var passwordRequest = 0
    /// 一覧の並べ方。この Mac で、どの保管庫にも共通に覚えておく。
    @AppStorage("entryOrder") private var order = EntryOrder.name
    @AppStorage("entryOrderAscending") private var ascending = true
    /// 検索欄にカーソルがあるか。保管庫を開いた直後は、まず検索と絞り込みをするので、検索欄から始める。
    @FocusState private var searchFocused: Bool

    var body: some View {
        Group {
            if let document = session.document, !session.screenLocked {
                HSplitView {
                    sidebar(document).frame(minWidth: 230, idealWidth: 275, maxWidth: 370)
                    if let entry = session.current {
                        EntryView(session: session, entry: entry).id(entry.id)
                    } else if document.entries.isEmpty {
                        ContentUnavailableView("項目がありません", systemImage: "key.horizontal",
                                               description: session.canModify ? Text("左下の「＋」で最初の項目を追加してください。") : nil)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ContentUnavailableView("項目を選択", systemImage: "key.horizontal",
                                               description: Text("左の一覧から開く項目を選んでください。"))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            } else {
                VStack(spacing: 16) {
                    Image(systemName: "key.horizontal.fill").font(.system(size: 38))
                        .foregroundStyle(.white).frame(width: 76, height: 76)
                        .background(accent.gradient, in: RoundedRectangle(cornerRadius: 20))
                    Text("Kagitaba").font(.system(size: 34, weight: .semibold, design: .rounded))
                    if session.screenLocked {
                        Label(session.url?.lastPathComponent ?? "保管庫", systemImage: "lock.doc").foregroundStyle(.secondary)
                        Text("未保存の編集を保ったまま画面をロックしました。パスフレーズを入力すると続きから編集できます。")
                            .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(width: 340)
                        SecureField(session.isPersonal ? "アーカイブ用のパスフレーズ" : "鍵のパスフレーズ", text: passwordInput)
                            .textFieldStyle(.roundedBorder).frame(width: 300).onSubmit { resume() }
                            .disabled(session.verifyingBiometrics)
                        Button("ロックを解除", action: resume).buttonStyle(.borderedProminent)
                            .disabled(password.isEmpty || session.busy || session.verifyingBiometrics)
                        if session.canResumeWithBiometrics || session.verifyingBiometrics {
                            Button { session.resumeWithBiometrics() } label: { Label("Touch ID で戻る", systemImage: "touchid") }
                                .disabled(session.verifyingBiometrics)
                        }
                    } else if let url = session.url {
                        Label(url.lastPathComponent, systemImage: "lock.doc").foregroundStyle(.secondary)
                        if session.enrollmentState == .expired {
                            Text(EnrollmentStore.expired).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(width: 340)
                        }
                        if session.selectedShared {
                            Text("共有保管庫です。自分の鍵（\(session.selectedKind?.title ?? "")）のパスフレーズを入力してください。").foregroundStyle(.secondary)
                        }
                        SecureField(session.selectedShared ? "鍵のパスフレーズ" : "アーカイブ用のパスフレーズ", text: passwordInput)
                            .textFieldStyle(.roundedBorder).frame(width: 300).onSubmit { unlock() }
                            .disabled(session.verifyingBiometrics)
                        Button("ロックを解除", action: unlock).buttonStyle(.borderedProminent)
                            .disabled(password.isEmpty || session.busy || session.verifyingBiometrics)
                        if session.sharedUnlockKeys.count > 1 && session.canUnlockWithBiometrics {
                            // 同じ Mac に登録した鍵が複数あれば、使う鍵を選んでもらう（照合は1回で済ませる）。
                            Menu {
                                ForEach(session.sharedUnlockKeys) { key in
                                    Button("fingerprint が \(key.fingerprint.prefix(8)) で始まる鍵") { session.unlockWithBiometrics(key: key) }
                                }
                            } label: { Label("Touch ID で開く", systemImage: "touchid") }.fixedSize()
                        } else if session.canUnlockWithBiometrics || session.verifyingBiometrics {
                            Button { session.unlockWithBiometrics() } label: { Label("Touch ID で開く", systemImage: "touchid") }
                                .disabled(session.verifyingBiometrics)
                        }
                        Button("別の保管庫を選ぶ") { password = ""; session.choose() }.buttonStyle(.link)
                            .disabled(session.verifyingBiometrics)
                    } else {
                        Text("保管庫を開くか、空の保管庫を作って使い始めます。").foregroundStyle(.secondary)
                        HStack {
                            Button("保管庫を開く…") { session.choose() }.buttonStyle(.borderedProminent)
                            Button("空の保管庫を作る…") { session.beginCreateVault() }
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .disabled(session.busy)
        .overlay {
            if session.busy {
                ProgressView(session.busyMessage)
                    .padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .onChange(of: session.url) { _, _ in password = "" }
        .onChange(of: session.lockRequests) { _, _ in password = "" }
        // Touch ID で戻ったときも、入力途中のパスフレーズを残さない。
        .onChange(of: session.screenLocked) { _, locked in if !locked { password = "" } }
        .tint(accent)
        .sheet(isPresented: Binding(get: { session.changingPassphrase && !session.screenLocked }, set: { if !$0 { session.cancelPassphraseChange() } })) {
            PassphraseChangeView(session: session)
        }
        .sheet(isPresented: Binding(get: { session.pendingTrust != nil }, set: { if !$0 { session.rejectTrust() } })) {
            TrustView(session: session)
        }
        .sheet(isPresented: Binding(get: { session.sharedOperation == .members && !session.screenLocked },
                                    set: { if !$0 { session.endSharedOperation() } })) {
            if let roster = session.rosterForEditing(), let me = session.sharedMemberID {
                SharedMembersEditView(session: session, roster: roster, me: me)
            }
        }
        .sheet(isPresented: Binding(get: { session.sharedOperation == .backups && !session.screenLocked },
                                    set: { if !$0 { session.endSharedOperation() } })) {
            SharedBackupImportView(session: session)
        }
        .sheet(isPresented: Binding(get: { session.sharedOperation == .personal && !session.screenLocked },
                                    set: { if !$0 { session.endSharedOperation() } })) {
            SharedPersonalImportView(session: session)
        }
        .sheet(isPresented: Binding(get: { session.creatingShared && !session.screenLocked }, set: { if !$0 { session.cancelCreateShared() } })) {
            CreateSharedView(session: session)
        }
        .sheet(isPresented: Binding(get: { session.showingMembers && session.shared != nil && !session.screenLocked },
                                    set: { if !$0 { session.showingMembers = false } })) {
            if let shared = session.shared { MembersView(shared: shared) { session.showingMembers = false } }
        }
        .sheet(isPresented: Binding(get: { session.creatingVault }, set: { if !$0 { session.cancelCreateVault() } })) {
            CreateVaultView(session: session)
        }
        // 画面だけを隠しているあいだはシートを閉じるが、入力途中の Draft は残し、解除後に再び開く。
        .sheet(item: Binding(get: { session.presentedDraft }, set: { if $0 == nil { session.dismissPresentedDraft() } })) { draft in
            EditorView(session: session, draft: draft).interactiveDismissDisabled()
        }
        .sheet(item: $session.preview) { file in
            if let entry = session.current, let record = session.document?.previewRecord(file, for: entry) {
                AttachmentPreviewView(file: file, record: record)
            }
        }
        .alert("Kagitaba", isPresented: Binding(get: { session.message != nil }, set: { if !$0 { session.message = nil } })) {
            Button("閉じる") { session.message = nil }
        } message: { Text(session.message ?? "") }
    }

    /// 入力と同時に、そのときのロック要求の世代を記録する。
    private var passwordInput: Binding<String> {
        Binding(get: { password }, set: { password = $0; passwordRequest = session.lockRequests })
    }

    private func unlock() {
        if passwordRequest == session.lockRequests { session.unlock(password) }
        password = ""
    }

    private func resume() {
        if passwordRequest == session.lockRequests { session.resume(password) }
        password = ""
    }

    private func sidebar(_ document: VaultDocument) -> some View {
        let filtered = document.entries.filter {
            $0.shelf == session.shelf && (!session.attachmentsOnly || document.linkedAttachments[$0.id] != nil) && $0.matches(session.search)
        }.sorted(by: order, ascending: ascending, referenced: session.referenceSnapshot)
        return VStack(alignment: .leading, spacing: 10) {
            Label(session.url?.lastPathComponent ?? "保管庫", systemImage: "lock.doc")
                .font(.headline).lineLimit(1).padding(.top, 16)
            TextField("タイトル、ウェブサイト、ユーザー名で検索", text: $session.search).textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .onAppear {
                    // 開いた直後と、表示だけを隠すロックから戻ったとき。項目を編集している途中なら、編集中の欄のカーソルを奪わない。
                    DispatchQueue.main.async { if session.draft == nil { searchFocused = true } }
                }
            let undetermined = document.entries.filter { $0.shelf == .undetermined }.count
            Picker("表示", selection: $session.shelf) {
                Text("項目").tag(Entry.Shelf.items)
                Text("ゴミ箱").tag(Entry.Shelf.trash)
                if undetermined > 0 || session.shelf == .undetermined {
                    Text("未確定（\(undetermined)）").tag(Entry.Shelf.undetermined)
                }
            }.pickerStyle(.segmented).labelsHidden()
            .help("「未確定」は、救出時に削除済みかどうかを確定できなかった項目です。")
            if !document.linkedAttachments.isEmpty {
                Toggle("添付のある項目のみ", isOn: $session.attachmentsOnly).toggleStyle(.checkbox)
            }
            Menu {
                Picker("並べ替えの条件", selection: $order) {
                    ForEach(EntryOrder.allCases) { Text($0.label).tag($0) }
                }.pickerStyle(.inline)
                Picker("順序", selection: $ascending) {
                    Text(order.dated ? "昇順（古い順）" : "昇順").tag(true)
                    Text(order.dated ? "降順（新しい順）" : "降順").tag(false)
                }.pickerStyle(.inline)
            } label: {
                Label("並べ替え：\(order.label)の\(ascending ? "昇順" : "降順")", systemImage: "arrow.up.arrow.down")
            }.menuStyle(.borderlessButton).fixedSize()
            // 利用者が一覧で選んだときだけ参照を記録する（検索や削除のあとの自動の選択では記録しない）。
            List(filtered, selection: Binding(get: { session.selection }, set: { row in
                session.selection = row
                if let row { session.noteReference(row) }
            })) { entry in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(entry.title).lineLimit(1)
                        if document.linkedAttachments[entry.id] != nil {
                            Image(systemName: "paperclip").font(.caption).accessibilityLabel("添付あり")
                        }
                        if !entry.issues.isEmpty {
                            Image(systemName: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary)
                                .accessibilityLabel("救出時の記録あり")
                        }
                    }
                    Text(entry.categoryName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }.padding(.vertical, 3).tag(entry.id)
            }.listStyle(.sidebar).scrollContentBackground(.hidden)
            HStack {
                Text("\(filtered.count) 件").foregroundStyle(.secondary)
                Spacer()
                Menu {
                    ForEach(ItemTemplate.allCases) { template in
                        Button(template.name) { session.startEdit(new: template) }
                    }
                } label: { Image(systemName: "plus") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("項目を追加").accessibilityLabel("項目を追加")
                    .disabled(!session.canModify)
            }.padding(.bottom, 12)
        }.padding(.horizontal, 14).background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: order) { _, _ in session.refreshReferences() }
        .onChange(of: ascending) { _, _ in session.refreshReferences() }
        .onChange(of: filtered.map(\.id)) { _, ids in
            // 選んでいた項目が一覧から外れたときだけ先頭を選ぶ。何も選んでいなければ、並べ替えや検索で項目を開かない。
            if let selected = session.selection, !ids.contains(selected) { session.selection = ids.first }
        }
    }
}

private struct PassphraseChangeView: View {
    @ObservedObject var session: VaultSession
    @State private var password = ""
    @State private var confirmation = ""
    @State private var removeBackups = false

    var body: some View {
        let problem = session.passphraseProblem(password, confirmation: confirmation)
        let backups = VaultFile.backupDirectoryName(for: session.url?.lastPathComponent ?? "保管庫.age")
        VStack(alignment: .leading, spacing: 14) {
            Text("パスフレーズを変更").font(.headline)
            Text("「" + (session.url?.lastPathComponent ?? "保管庫") + "」を新しいパスフレーズで暗号化して保存します。")
            if session.dirty { Text("未保存の編集内容も一緒に保存します。") }
            NewPassphraseFields(password: $password, confirmation: $confirmation, problem: problem)
            Toggle("古いバックアップを削除する", isOn: $removeBackups)
            Text(removeBackups ? "変更に成功したら、「\(backups)」のバックアップをすべて削除します。変更前の状態には戻せなくなります。" :
                    "「\(backups)」のバックアップは、変更前のパスフレーズで開けます。パスフレーズが漏れたおそれがある場合は削除してください。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("キャンセル") { session.cancelPassphraseChange() }.keyboardShortcut(.cancelAction)
                Button("変更して保存") { session.changePassphrase(password, confirmation: confirmation, removeBackups: removeBackups) }
                    .keyboardShortcut(.defaultAction).disabled(!session.isPersonal || problem != nil)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(24).frame(width: 440)
        .onDisappear { password = ""; confirmation = ""; removeBackups = false }
    }
}

/// 「メンバーを確認…」。名簿、役割、fingerprint、世代、確認用の文字列を出す。
private struct MembersView: View {
    let shared: SharedVaultInfo
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("メンバーを確認").font(.headline)
            Text("第\(shared.generation)世代。新しいメンバーが初めて開くときは、次の確認用の文字列を対面か通話で伝えてください。")
                .fixedSize(horizontal: false, vertical: true)
            Text(shared.confirmation).font(.body.monospaced()).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(shared.members, id: \.id) { member in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(member.name)（\(member.isEditor ? "編集者" : "閲覧者")）").bold()
                            if !member.email.isEmpty { Text(member.email).font(.callout) }
                            Text("\(SharedKey(recipient: member.recipient).kind.title)　fingerprint " + SharedKey(recipient: member.recipient).displayFingerprint)
                                .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.scrollIndicators(.visible).frame(maxHeight: 300)
            Text("メールアドレスは名簿の名札で、本人確認には使いません。").font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("閉じる", action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 520)
    }
}

/// 初めて開く共有用の保管庫を、担当者の表示と照らし合わせる。一致を確かめるまで、項目を見せない。
private struct TrustView: View {
    @ObservedObject var session: VaultSession

    var body: some View {
        let pending = session.pendingTrust
        VStack(alignment: .leading, spacing: 14) {
            if let reason = pending?.reason {
                Text("この Mac の記録と食い違います").font(.headline)
                Text(reason).fixedSize(horizontal: false, vertical: true)
                if let comparison = pending?.comparison {
                    Text(comparison).font(.callout.monospacedDigit()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("共有保管庫を初めて開きます").font(.headline)
            }
            if pending?.aligned == true {
                Text("この Mac の記録にあって、このファイルにない世代は、すべてあなたの署名です。記録をこのファイルに合わせると開けます。合わせた記録にない世代の変更は、このファイルには入っていないので、必要なら入れ直してください。")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("やめる") { session.rejectTrust() }.keyboardShortcut(.cancelAction)
                    Button("記録を合わせて開く") { session.acceptTrust() }
                }
            } else {
                Text((pending?.reason == nil ? "この Mac では、この共有保管庫を初めて開きます。" : "担当者が今の保管庫だと確かめた場合だけ、記録を置き換えて開けます。")
                     + "担当者の Kagitaba の「メンバーを確認…」に出る確認用の文字列と、次の文字列が一致することを、対面か通話で確かめてください。メールやチャットで受け取った文字列とは比べないでください。")
                    .fixedSize(horizontal: false, vertical: true)
                Text(pending?.confirmation ?? "")
                    .font(.body.monospaced()).textSelection(.enabled)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                Text("一致したら、この Mac にこの世代を記録して開きます。以後は、この世代の続きだけを開きます。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("一致しない・やめる") { session.rejectTrust() }.keyboardShortcut(.cancelAction)
                    Button("一致した") { session.acceptTrust() }
                }
            }
        }
        .padding(24).frame(width: 480)
    }
}

/// 「共有保管庫を作る…」。署名用の鍵のある自分の鍵を選び、名簿に載せる名前と鍵のパスフレーズを入力する。
private struct CreateSharedView: View {
    @ObservedObject var session: VaultSession
    @State private var keys: [SharedKey] = []
    @State private var selected: SharedKey?
    @State private var name = UserDefaults.standard.string(forKey: "SharedMemberName") ?? ""
    @State private var email = UserDefaults.standard.string(forKey: "SharedMemberEmail") ?? ""
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("共有保管庫を作る").font(.headline)
            Text("あなた1人が編集者の、空の共有保管庫を作ります。ほかのメンバーは、あとで名簿に足します。")
                .fixedSize(horizontal: false, vertical: true)
            if keys.isEmpty {
                Text("署名用の鍵のある鍵がありません。「ファイル」→「共有保管庫」→「自分の鍵を管理…」で、鍵と署名用の鍵を作ってください。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Form {
                    Picker("鍵", selection: $selected) {
                        ForEach(keys) { key in Text("\(key.kind.title)　fingerprint " + key.displayFingerprint.prefix(17)).tag(Optional(key)) }
                    }
                    TextField("名前", text: $name)
                    TextField("メールアドレス", text: $email)
                    SecureField("鍵のパスフレーズ", text: $password)
                }
            }
            HStack {
                Spacer()
                Button("キャンセル") { session.cancelCreateShared() }.keyboardShortcut(.cancelAction)
                Button("保存先を選んで作る…") {
                    guard let selected else { return }
                    UserDefaults.standard.set(name, forKey: "SharedMemberName")
                    UserDefaults.standard.set(email, forKey: "SharedMemberEmail")
                    let secret = password
                    password = ""
                    // シートを閉じてから保存先のパネルを出す。
                    DispatchQueue.main.async { session.createSharedVault(key: selected, passphrase: secret, name: name, email: email) }
                    session.cancelCreateShared()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selected == nil || name.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(24).frame(width: 480)
        .onAppear { keys = session.keysForCreatingShared(); selected = keys.first }
    }
}

/// 新しいパスフレーズを2回入力する欄と、その検査結果。
struct NewPassphraseFields: View {
    @Binding var password: String
    @Binding var confirmation: String
    let problem: String?

    var body: some View {
        SecureField("新しいパスフレーズ", text: $password)
        SecureField("新しいパスフレーズ（確認）", text: $confirmation)
        if let problem, !confirmation.isEmpty || password.utf8.count > 65536 {
            Text(problem).font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct CreateVaultView: View {
    @ObservedObject var session: VaultSession
    @State private var password = ""
    @State private var confirmation = ""

    var body: some View {
        let problem = VaultSession.newPassphraseProblem(password, confirmation: confirmation)
        VStack(alignment: .leading, spacing: 14) {
            Text("空の保管庫を作る").font(.headline)
            Text("保管庫を開くためのパスフレーズを決めてください。忘れると保管庫を開けなくなります。十分に長いものを選び、保管庫とは別に控えてください。")
                .fixedSize(horizontal: false, vertical: true)
            NewPassphraseFields(password: $password, confirmation: $confirmation, problem: problem)
            HStack {
                Spacer()
                Button("キャンセル") { session.cancelCreateVault() }.keyboardShortcut(.cancelAction)
                Button("保存先を選んで作成…") { session.createVault(password, confirmation: confirmation) }
                    .keyboardShortcut(.defaultAction).disabled(problem != nil)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(24).frame(width: 440)
        .onDisappear { password = ""; confirmation = "" }
    }
}

private struct EntryView: View {
    @ObservedObject var session: VaultSession
    let entry: Entry
    @State private var revealed = false
    @State private var copied = false
    @State private var confirmingRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(session.dirty ? "未保存の変更" : "保存済み", systemImage: session.dirty ? "circle.fill" : "checkmark.circle")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if copied { Text("コピーしました（30秒後に消去）").font(.caption).foregroundStyle(.secondary) }
                Button("保存") { session.save(asCopy: false) }.disabled(!session.canModify || !session.dirty)
                Button { if session.canClose() { session.lock() } } label: { Image(systemName: "lock") }
                    .accessibilityLabel("ロック").help("保管庫をロック")
            }
            Divider()
            Text(entry.categoryName).font(.callout).foregroundStyle(accent)
            Text(entry.title).font(.system(size: 27, weight: .semibold)).textSelection(.enabled)
            if !entry.website.isEmpty {
                HStack {
                    if revealed { Text(verbatim: entry.website).foregroundStyle(.secondary) }
                    else { Text("ウェブサイト").foregroundStyle(.secondary) }
                    copyButton(entry.website)
                }
            }
            RescueNotes(entry: entry, canModify: session.canModify)
            if entry.editable {
                HStack {
                    Button("編集") { session.startEdit(reveal: revealed) }.disabled(!session.canModify)
                    Toggle("値を表示", isOn: $revealed).toggleStyle(.checkbox)
                    Spacer()
                    Menu {
                        Button("詳細 JSON を編集…") { session.startEdit(raw: true) }
                        if entry.shelf != .items { Button(entry.undetermined ? "項目として残す" : "ゴミ箱から戻す") { session.setDeleted(false) } }
                        if entry.shelf != .trash { Button("ゴミ箱に移す") { session.setDeleted(true) } }
                        if entry.shelf == .trash { Button("保管庫から削除…", role: .destructive) { confirmingRemoval = true } }
                    } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                        .accessibilityLabel("項目のほかの操作").help("詳細 JSON の編集、ゴミ箱への移動など")
                        .disabled(!session.canModify)
                }
                .confirmationDialog("「\(entry.title)」を保管庫から削除しますか？", isPresented: $confirmingRemoval) {
                    Button("保管庫から削除", role: .destructive) { session.removeFromVault() }
                        .disabled(!session.canModify)
                    Button("キャンセル", role: .cancel) {}
                } message: {
                    Text("項目と、その項目の添付を保管庫から取り除きます。保存すると保管庫からは元に戻せませんが、直近\(VaultFile.backupGenerations)世代のバックアップには残ります。")
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        AttachmentSection(session: session, attachments: session.document?.linkedAttachments[entry.id] ?? [])
                        let fields = (try? session.document?.details(entry.id)).map(VaultField.read) ?? []
                        if fields.isEmpty && session.canModify {
                            Text("詳細はメニューの「詳細 JSON を編集」で確認できます。").foregroundStyle(.secondary)
                        }
                        ForEach(fields) { field in
                            HStack {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(field.label).font(.caption).foregroundStyle(.secondary)
                                    if !revealed { Text("••••••••").accessibilityLabel("非表示") }
                                    else if field.multiline && !field.value.isEmpty {
                                        // 鍵や復旧コードのような長い値は、改行を保って等幅で出す。長ければ詳細全体のスクロールで読む。
                                        Text(verbatim: field.value).font(.system(.body, design: .monospaced))
                                    }
                                    else { Text(verbatim: field.value.isEmpty ? "（空欄）" : field.value) }
                                }
                                Spacer()
                                copyButton(field.value)
                            }.padding(.vertical, 12)
                            Divider()
                        }
                    }
                    // 縦のスクロールバーが、右端のコピーのボタンに重ならないようにする。
                    .padding(.trailing, 16)
                }
            } else {
                ScrollView {
                    AttachmentSection(session: session, attachments: session.document?.linkedAttachments[entry.id] ?? [])
                }.frame(maxHeight: 180)
                Text(entry.status == "failed" ? "この項目は救出時に読み取れませんでした。" : "この記録は読み取り専用です。")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func copyButton(_ value: String) -> some View {
        Button {
            guard session.copy(value) else { return }
            if let row = session.selection { session.noteReference(row) }
            copied = true
            Task { try? await Task.sleep(for: .seconds(2)); copied = false }
        } label: { Image(systemName: "doc.on.doc") }
        .buttonStyle(.borderless).disabled(value.isEmpty)
        .help("コピー（30秒後にクリップボードから消去）").accessibilityLabel("コピー")
    }
}

private struct EditorView: View {
    @ObservedObject var session: VaultSession
    @ObservedObject var draft: Draft
    /// 生成のポップオーバーを開いている欄のパス。
    @State private var generatingFor: [String]?

    /// ゴミ箱の項目では、添付を足すことも取り除くこともできない。
    private var attachmentsEditable: Bool { session.canModify && (draft.row == nil || session.current?.shelf != .trash) }

    private var editingFields: some View {
        Group {
            TextField("タイトル", text: $draft.title).textFieldStyle(.roundedBorder)
            TextField("ウェブサイト（任意）", text: $draft.website).textFieldStyle(.roundedBorder)
            if !draft.loginOrigins.isEmpty {
                // Chrome 拡張機能の承認の画面で加えたログイン先。ウェブサイトに加えて照合する。
                Text("加えたログイン先（Chrome 拡張機能）").font(.caption).foregroundStyle(.secondary)
                // 件数が多くても編集画面からはみ出さないよう、高さを決めてスクロールする。
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(draft.loginOrigins, id: \.self) { origin in
                            HStack {
                                Text(verbatim: origin).textSelection(.enabled)
                                Button { draft.removeLoginOrigin(origin) } label: { Image(systemName: "minus.circle") }
                                    .buttonStyle(.borderless).help("このログイン先を削除").accessibilityLabel("ログイン先 \(origin) を削除")
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 72)
            }
            if draft.rawMode {
                Text("詳細 JSON").font(.headline)
                TextEditor(text: $draft.raw).font(.system(.body, design: .monospaced)).border(.quaternary)
            } else {
                Toggle("値を表示して編集", isOn: $draft.reveal)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach($draft.fields) { $field in
                            if field.custom {
                                // 追加した欄だけ、名前を変えたり消したりできる。
                                HStack {
                                    TextField("欄の名前", text: $field.label).textFieldStyle(.plain).font(.caption).foregroundStyle(.secondary)
                                    Button { draft.removeField(field.id) } label: { Image(systemName: "minus.circle") }
                                        .buttonStyle(.borderless).help("この欄を削除").accessibilityLabel("「\(field.label)」の欄を削除")
                                }
                            } else {
                                Text(field.label).font(.caption).foregroundStyle(.secondary)
                            }
                            if field.multiline {
                                // 複数行の欄は、値を表示しているときだけ編集できる（伏せたまま書き換えると、改行や中身を確かめられない）。
                                if draft.reveal {
                                    TextEditor(text: $field.value).font(.system(.body, design: .monospaced))
                                        .frame(height: 140).border(.quaternary).accessibilityLabel(field.label)
                                } else {
                                    Text(field.value.isEmpty ? "（空欄）　「値を表示して編集」を入れると編集できます。" : "••••••••　「値を表示して編集」を入れると編集できます。")
                                        .foregroundStyle(.secondary)
                                }
                            } else {
                                HStack {
                                    if draft.reveal {
                                        TextField(field.label, text: $field.value, axis: .vertical).lineLimit(1...8).textFieldStyle(.roundedBorder)
                                    } else {
                                        SecureField(field.label, text: $field.value).textFieldStyle(.roundedBorder)
                                    }
                                    if field.canGeneratePassword {
                                        Button("生成…") { generatingFor = field.id }
                                            .popover(isPresented: Binding(get: { generatingFor == field.id }, set: { if !$0 { generatingFor = nil } })) {
                                                PasswordGeneratorView { field.value = $0; generatingFor = nil }
                                            }
                                    }
                                }
                            }
                        }
                        Menu("欄を追加") {
                            Button("テキストの欄") { draft.addField(concealed: false) }
                            Button("伏せ字の欄") { draft.addField(concealed: true) }
                            Button("複数行のテキストの欄") { draft.addField(concealed: false, multiline: true) }
                        }.fixedSize()
                        // 添付は欄と同じスクロールの領域の末尾に置く。別の領域にすると、添付が無いときも高さを取り、欄が見える範囲が狭くなる。
                        if attachmentsEditable {
                            Divider()
                            AttachmentEditor(session: session, draft: draft)
                        }
                    }
                }
            }
            if draft.rawMode, attachmentsEditable {
                ScrollView {
                    AttachmentEditor(session: session, draft: draft)
                }.frame(maxHeight: 100)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(draft.template.map { "\($0.name)を追加" } ?? "項目を編集").font(.title2.bold())
            editingFields.disabled(!session.canModify)
            if !draft.error.isEmpty { Text(draft.error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("キャンセル") { session.draft = nil }.keyboardShortcut(.cancelAction)
                Button("変更を適用") {
                    do {
                        try session.apply(draft)
                    } catch { draft.error = (error as? VaultError)?.localizedDescription ?? VaultError.invalidDetails.localizedDescription }
                }.buttonStyle(.borderedProminent)
                    .disabled(!session.canModify || draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.labelsValid)
            }
        }.padding(24).frame(width: 540, height: 575).disableAutocorrection(true)
        .disabled(session.busy)
        .overlay {
            if session.busy { ProgressView(session.busyMessage).padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) }
        }
    }
}

/// パスワードの候補を作り、確かめてから欄に反映する。候補は「この値を使う」まで欄に入れない。
private struct PasswordGeneratorView: View {
    let use: (String) -> Void
    @State private var length = PasswordGenerator.defaultLength
    @State private var symbols = true
    @State private var revealed = false
    @State private var candidate = PasswordGenerator.generate(length: PasswordGenerator.defaultLength, symbols: true)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("パスワードを生成").font(.headline)
            Stepper("長さ：\(length) 文字", value: $length, in: PasswordGenerator.lengths)
            Toggle("記号を含める（\(String(PasswordGenerator.symbols))）", isOn: $symbols)
            Text("英大文字・英小文字・数字は必ず含めます。取り違えやすい 0 O 1 I l は使いません。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Group {
                if revealed { Text(verbatim: candidate).font(.system(.body, design: .monospaced)) }
                else { Text(String(repeating: "•", count: candidate.count)).accessibilityLabel("非表示の候補") }
            }.lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            .padding(8).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            Toggle("候補を表示", isOn: $revealed)
            HStack {
                Button("再生成") { regenerate() }
                Spacer()
                Button("この値を使う") { use(candidate) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16).frame(width: 340)
        .onChange(of: length) { _, _ in regenerate() }
        .onChange(of: symbols) { _, _ in regenerate() }
    }

    private func regenerate() {
        candidate = PasswordGenerator.generate(length: length, symbols: symbols)
    }
}

/// 救出時に AgileDump が記録した問題と、未確定の削除状態を示す。
private struct RescueNotes: View {
    let entry: Entry
    let canModify: Bool

    var body: some View {
        if entry.undetermined || !entry.issues.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Label("救出時の記録", systemImage: "exclamationmark.triangle").font(.callout.bold())
                if entry.undetermined {
                    Text("削除済みかどうかを確定できませんでした（\(entry.deletionSources)）。"
                         + (entry.editable && canModify ? "メニューの「項目として残す」か「ゴミ箱に移す」で決めてください。" : ""))
                }
                ForEach(entry.issues, id: \.self) { code in
                    Text("・" + Entry.issueDescription(code)).foregroundStyle(.secondary)
                }
            }.font(.callout).padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}
