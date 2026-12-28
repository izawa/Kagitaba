import AppKit
import SwiftUI
import CryptoKit

/// 編集シートの入力内容。画面だけを隠す自動ロックのあいだも、入力途中の値を保つ。
@MainActor
final class Draft: ObservableObject, Identifiable {
    let row: Int?
    /// 新しい項目にも、ファイルを選ぶ前に親の識別子を付けておく。
    let uuid: String
    let savedAttachments: [VaultAttachment]
    @Published private(set) var addedAttachments: [PendingAttachment] = []
    @Published private(set) var removedAttachments: Set<Int> = []
    /// 新しい項目の種類。既存の項目を編集するときは nil。
    let template: ItemTemplate?
    let rawMode: Bool
    @Published var title: String
    @Published var website: String
    @Published var raw: String
    @Published var fields: [VaultField]
    @Published var reveal = false
    @Published var error = ""
    /// 削除する、保存済みの追加した欄のオブジェクトのパス。編集を始めた時点の添字で持つ。
    @Published private(set) var removed: [[String]] = []
    /// Chrome 拡張機能の承認の画面で加えたログイン先。編集画面では削除だけができる。
    @Published private(set) var loginOrigins: [String]
    private let originalLoginOrigins: [String]
    /// 編集を始めたときのウェブサイト。変えたときだけ書く（移行元のデータのウェブサイトを、ほかの欄の編集で確かめた扱いにしない）。
    private let originalWebsite: String
    /// 編集を始めたときのタイトルと詳細 JSON。中身を実際に変えたか（更新日時を書くか）を決めるのに使う。
    private let originalTitle: String
    private let originalRaw: String

    init(row: Int?, template: ItemTemplate? = nil, title: String, website: String, details: String, rawMode: Bool,
         loginOrigins: [String] = [], uuid: String = VaultDocument.makeID(), attachments: [VaultAttachment] = []) {
        self.row = row
        self.uuid = uuid
        savedAttachments = attachments
        self.template = template
        self.rawMode = rawMode
        self.title = title
        self.website = website
        originalWebsite = website
        originalTitle = title
        originalRaw = details
        raw = details
        fields = VaultField.read(details)
        self.loginOrigins = loginOrigins
        originalLoginOrigins = loginOrigins
    }

    /// ファイルの選択時と「変更を適用」で同じ項目の行を作り、実際の大きさを確かめる。
    func editItem(in doc: inout VaultDocument, at time: Date) throws -> Int {
        let id = try row ?? doc.add(template ?? .login, at: time, uuid: uuid)
        try doc.change(id, changes, at: time)
        return id
    }

    func addAttachment(_ file: PendingAttachment, in document: VaultDocument, at time: Date) throws {
        var copy = document
        let id = try editItem(in: &copy, at: time)
        try copy.checkAttachments(for: id, adding: addedAttachments + [file], removing: removedAttachments)
        addedAttachments.append(file)
        error = ""
    }

    func removeAttachment(_ file: PendingAttachment) {
        addedAttachments.removeAll { $0.id == file.id }
        error = ""
    }

    func removeAttachment(_ file: VaultAttachment) {
        guard file.source == .vault, savedAttachments.contains(file) else { return }
        removedAttachments.insert(file.id)
        error = ""
    }

    func removeLoginOrigin(_ origin: String) {
        loginOrigins.removeAll { $0 == origin }
    }

    /// ログイン先を変えたときだけ書く（壊れた vault_login_origins の項目では一覧が空で、変えられない）。
    private var changedLoginOrigins: [String]? { loginOrigins == originalLoginOrigins ? nil : loginOrigins }

    func addField(concealed: Bool, multiline: Bool = false) {
        fields.append(.new(concealed: concealed, multiline: multiline))
    }

    /// 追加した欄を消す。まだ保存していない欄は下書きから消すだけ。
    func removeField(_ id: [String]) {
        guard let index = fields.firstIndex(where: { $0.id == id }), fields[index].custom else { return }
        let field = fields.remove(at: index)
        if !field.isNew { removed.append(field.objectPath) }
    }

    /// 追加した欄の名前が空でないか。空なら適用できない。詳細 JSON を直接編集するときは検査しない。
    var labelsValid: Bool {
        rawMode || fields.allSatisfy { !$0.custom || !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// 中身を実際に変えたか。新しい項目の下書きは常に true。変えていなければ、適用しても更新日時を書かない。
    var modified: Bool {
        if row == nil || !addedAttachments.isEmpty || !removedAttachments.isEmpty { return true }
        let same = { (a: String, b: String) in Array(a.utf8) == Array(b.utf8) }
        if !same(title, originalTitle) || !same(website, originalWebsite) || changedLoginOrigins != nil { return true }
        // 前後の空白は適用時に取り除くので、比べるときも除く。
        let trimmed = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines) }
        if rawMode { return !same(trimmed(raw), trimmed(originalRaw)) }
        return fields.contains { $0.isNew || $0.changed || ($0.custom && !same(trimmed($0.label), $0.originalLabel)) } || !removed.isEmpty
    }

    /// 下書きを、保管庫に適用する変更にする。パスはすべて編集を始めた時点の details を指す。
    var changes: VaultDocument.Change {
        let changedWebsite = Array(website.utf8) == Array(originalWebsite.utf8) ? nil : website
        if rawMode { return .init(title: title, website: changedWebsite, details: raw, loginOrigins: changedLoginOrigins) }
        let existing = fields.filter { !$0.isNew }
        let added = fields.compactMap { field in field.newKey.map { (field, $0) } }.map { field, key in
            VaultDocument.FieldAdd(key: key, label: field.label.trimmingCharacters(in: .whitespacesAndNewlines), concealed: field.concealed, multiline: field.multiline, value: field.value)
        }
        let renamed = existing.filter { $0.custom && $0.renamed }.map {
            VaultDocument.FieldRename(path: $0.objectPath, label: $0.label.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return .init(fields: existing.filter(\.changed).map { .init(path: $0.path, value: $0.value) }, title: title, website: changedWebsite,
                     rename: renamed.isEmpty ? nil : renamed, remove: removed.isEmpty ? nil : removed, add: added.isEmpty ? nil : added,
                     loginOrigins: changedLoginOrigins)
    }
}

@MainActor
final class VaultSession: ObservableObject {
    /// 保管庫を開く、項目を変える、ロックするたびに世代を増やす。新しい文書が見える前に、古い世代の承認を失効させる。
    @Published private(set) var document: VaultDocument? { willSet { vaultGeneration &+= 1 } didSet { refreshReferences() } }
    /// 別名で保存すると、別の保管庫になる。同じ場所への保存では世代を変えない。
    @Published private(set) var url: URL? { willSet { if newValue != url { vaultGeneration &+= 1 } } didSet { if oldValue != url { refreshReferences() } } }
    /// 一覧を参照日で並べるときに使う、行番号ごとの参照日時。項目を選ぶたびに一覧が動かないよう、
    /// 保管庫を開いたとき、項目を変えたとき、並べ方を変えたときにだけ取り直す。
    @Published private(set) var referenceSnapshot: [Int: Int] = [:]
    /// 保管庫の世代。ブラウザへの入力の承認を、承認したときの保管庫と行番号に結び付けるために使う。
    @Published private(set) var vaultGeneration = 0
    @Published private(set) var busy = false
    /// 実行中の処理の説明。進捗表示に使う。
    @Published private(set) var busyMessage = ""
    @Published private(set) var dirty = false
    /// 開いている共有用の保管庫。個人用の保管庫を開いているときと、何も開いていないときは nil。
    @Published private(set) var shared: SharedVaultInfo?
    /// 初めて開く共有用の保管庫の、照らし合わせを待っているあいだ。
    @Published private(set) var pendingTrust: PendingTrust?
    /// 「共有保管庫を作る…」のシートを出しているあいだ。
    @Published private(set) var creatingShared = false
    /// 「メンバーを確認…」のシートを出しているあいだ。
    @Published var showingMembers = false
    /// 選んでいるファイルが共有用の保管庫か。解錠の欄の文面を変える。
    @Published private(set) var selectedKind: SharedKeyKind?
    var selectedShared: Bool { selectedKind != nil }
    /// 保管庫を書き換えてよいか。共有用の保管庫は、第2段階では全員が閲覧のみで開く（docs/sharing.md の「実装の順番と公開」）。
    var canModify: Bool { shared == nil || editing != nil }
    /// 個人用の保管庫を開いているか、何も開いていないか。別名で保存、パスフレーズの変更、保管庫のパスでの Touch ID の登録は、
    /// 共有用の保管庫では編集者でも使えない。
    var isPersonal: Bool { shared == nil }
    /// Chrome 拡張機能の承認のパネルから項目を作ったりログイン先を加えたりしてよいか。閲覧者は入力だけができる。
    /// 書き換えると未保存の編集になり、保存は利用者が行う（共有用では保存のたびに全員へ暗号化して署名するため）。
    var canModifyFromBrowser: Bool { canModify }
    /// 編集者として開いた共有用の保管庫の、保存に使う情報。閲覧のみのときと個人用のときは nil。
    private var editing: SharedEditing?
    /// 開いている共有用の保管庫の、検証を終えた最新の世代。保存のたびに新しい世代に替える。
    private var sharedVault: SharedVault?
    @Published var selection: Int?
    @Published var shelf = Entry.Shelf.items
    @Published var attachmentsOnly = false
    @Published var preview: VaultAttachment?
    @Published var search = ""
    @Published var draft: Draft?
    @Published private(set) var changingPassphrase = false
    @Published private(set) var creatingVault = false
    @Published var message: String?
    /// 未保存の編集を残したまま、画面だけを隠している状態。
    @Published private(set) var screenLocked = false { willSet { if newValue { vaultGeneration &+= 1 } } }
    /// ロックや自動ロックの要求ごとに増える。画面はこれを見て解除欄の入力を消す。
    @Published private(set) var lockRequests = 0
    /// 指紋の照合を待っているあいだ true。二重に照合を始めないために使う。
    @Published private(set) var verifyingBiometrics = false
    /// 進行中の照合。古い照合の完了が新しい照合の状態を書き換えないよう、完了時にこれと照らし合わせる。
    private var biometricAttempt: BiometricAttempt<Void>?
    /// 進行中の、ロックした保管庫を開く照合。
    private var unlockAttempt: BiometricAttempt<EnrolledPassphrase>?
    /// 選んでいる保管庫の Touch ID の登録について、パスフレーズを最後に入力した日時。登録がなければ nil。
    @Published private(set) var enrollmentEnteredAt: Date?
    /// 復号して開いている途中。このあいだはロックと保管庫の切り替えを受け付け、復号の結果を捨てる。
    private var unlocking = false
    /// 開いている保管庫のパスフレーズを、最後に入力して確かめた日時。Touch ID の期限の起点にする。
    private var passphraseVerifiedAt: Date?
    /// 「Touch ID で戻る」に使う鍵。保管庫を開く操作の始めに、その時点で登録されている指紋に結び付けて作る。
    /// あとから指紋を足すと使えなくなるので、Mac のログインパスワードで指紋を足しても戻れない。ロックで捨てる。
    private var resumeKey: Data?
    /// いまのロックが自動ロック（無操作、スリープ、画面ロックなど）によるものか。手動のロックや保管庫の切り替えでは false。
    /// Chrome の要求で保管庫を自動で開くのは、起動直後と、自動ロックのあとに限る。
    private var lockedAutomatically = false
    /// Touch ID で開けなかった保管庫と、その理由。次にその保管庫をパスフレーズで開いたとき、登録を更新するかたずねる。
    private var pendingRenewals: [URL: EnrollmentUpdate] = [:]
    /// ウインドウにシートとして出している、保存先やファイルを選ぶパネルか、添付の確認。
    private var modalSheet: NSWindow?
    /// シートを出している間は、メニューやボタンから別のパネルや確認を始めない。
    var sheetOpen: Bool { modalSheet != nil }
    private var autoLockRequested = false
    private var key = Data()
    private var version: SHA256.Digest?

    /// 暗号文、保存先、照合する版、バックアップをすべて消すかどうかを受け取って書き込む。
    private let writeArchive: @Sendable (Data, URL, SHA256.Digest?, Bool) throws -> VaultFile.Outcome
    private let clipboard: Clipboard
    private let biometrics: Biometrics
    private let enrollments: Enrollments
    /// Touch ID の登録を更新するかを利用者にたずねる。更新するなら true。試験では差し替える。
    private let askEnrollmentUpdate: @MainActor (EnrollmentUpdate, String) -> Bool
    /// 今の時刻。試験では差し替えて、Touch ID の期限を確かめる。
    private let now: () -> Date
    /// この Mac の参照履歴。既定はメモリにだけ置く記録。アプリはアプリの設定に置く記録を渡す。
    private let references: ReferenceLog
    /// 共有用の保管庫を開く鍵と、この Mac の記録。記録の既定はメモリにだけ置く。アプリは .keychain を渡す。
    private let sharedKeys: SharedKeyStore
    private let sharedTrust: SharedTrustStore
    private let sharedSigning: SharedSigningStore
    /// 書き出したファイルを Finder で示す。試験では何もしない（Finder のウインドウを開かない）。
    private let reveal: (URL) -> Void

    /// enrollments の既定は何も保存しない登録。アプリは .keychain を渡す。
    init(clipboard: Clipboard? = nil, biometrics: Biometrics = .touchID, enrollments: Enrollments = .none,
         askEnrollmentUpdate: @escaping @MainActor (EnrollmentUpdate, String) -> Bool = { EnrollmentUpdate.ask($0, name: $1) },
         now: @escaping () -> Date = { Date() }, references: ReferenceLog = ReferenceLog(defaults: nil),
         sharedKeys: SharedKeyStore = SharedKeyStore(), sharedTrust: SharedTrustStore = .memory(),
         sharedSigning: SharedSigningStore = .memory(), reveal: @escaping (URL) -> Void = { _ in }, writeArchive: @escaping @Sendable (Data, URL, SHA256.Digest?, Bool) throws -> VaultFile.Outcome = {
        try VaultFile.write($0, to: $1, expected: $2, purgeBackups: $3)
    }) {
        self.clipboard = clipboard ?? Clipboard()
        self.biometrics = biometrics
        self.enrollments = enrollments
        self.askEnrollmentUpdate = askEnrollmentUpdate
        self.now = now
        self.references = references
        self.sharedKeys = sharedKeys
        self.sharedTrust = sharedTrust
        self.sharedSigning = sharedSigning
        self.reveal = reveal
        self.writeArchive = writeArchive
    }

    /// 一覧を並べるための参照日時を取り直す。
    func refreshReferences() {
        guard let url, let document else { referenceSnapshot = [:]; return }
        referenceSnapshot = references.times(vault: url, items: document.referenceIdentities())
    }

    /// 項目を参照したことを、この Mac に記録する。保管庫は変えない（保存を求めない）。一覧の並びは次に取り直すまで変えない。
    func noteReference(_ row: Int) {
        guard !screenLocked, let url, let identity = document?.referenceIdentities()[row] else { return }
        references.record(vault: url, item: identity, at: VaultDocument.seconds(now()))
    }

    /// すべての保管庫の参照履歴を消す。
    func clearReferences() {
        references.clear()
        refreshReferences()
    }

    var current: Entry? { document?.entries.first { $0.id == selection } }

    enum Readiness { case ready, busy, locked }

    /// ブラウザに秘密を渡せる状態か。画面を隠していれば（下書きや処理が残っていても）locked、
    /// 処理の途中かシートやパネルを開いていれば busy、保管庫を開いていなければ locked。
    var readiness: Readiness {
        if screenLocked { return .locked }
        // 名簿の変更、取り込み、信頼の確認、メンバーの確認のシートを出しているあいだも、Chrome に秘密を渡さない。
        if busy || verifyingBiometrics || draft != nil || preview != nil || changingPassphrase || creatingVault || creatingShared
            || sharedOperation != nil || showingMembers || pendingTrust != nil || modalSheet != nil || NSApp?.modalWindow != nil {
            return .busy
        }
        return document == nil ? .locked : .ready
    }

    /// 編集シートに表示する Draft。画面を隠しているあいだはシートを閉じるが、Draft は残す。
    var presentedDraft: Draft? { screenLocked ? nil : draft }

    func dismissPresentedDraft() {
        if !screenLocked { draft = nil }
    }

    var canChangePassphrase: Bool {
        isPersonal && document != nil && !busy && !screenLocked && preview == nil && draft == nil && !changingPassphrase
    }

    func beginPassphraseChange() {
        if canChangePassphrase { changingPassphrase = true }
    }

    func cancelPassphraseChange() {
        changingPassphrase = false
    }

    /// 新しいパスフレーズの検査。空白の除去や Unicode の正規化はせず、UTF-8 のバイト列で比べる。
    static func newPassphraseProblem(_ password: String, confirmation: String) -> String? {
        if password.isEmpty { return "新しいパスフレーズを入力してください。" }
        if password.utf8.count > 65536 { return "パスフレーズは UTF-8 で 65,536 バイト以内にしてください。" }
        if !password.utf8.elementsEqual(confirmation.utf8) { return "確認用のパスフレーズが一致しません。" }
        return nil
    }

    func passphraseProblem(_ password: String, confirmation: String) -> String? {
        if let problem = Self.newPassphraseProblem(password, confirmation: confirmation) { return problem }
        if key.elementsEqual(password.utf8) { return "現在と異なるパスフレーズを入力してください。" }
        return nil
    }

    var canCreateVault: Bool {
        document == nil && !busy && !screenLocked && !creatingVault && !verifyingBiometrics
    }

    func beginCreateVault() {
        if canCreateVault { creatingVault = true }
    }

    func cancelCreateVault() {
        creatingVault = false
    }

    /// パスフレーズを検査し、保存先を選んでもらって空の保管庫を作る。
    func createVault(_ password: String, confirmation: String) {
        guard creatingVault, !busy, Self.newPassphraseProblem(password, confirmation: confirmation) == nil else { return }
        let panel = NSSavePanel()
        panel.title = "空の保管庫を作る"
        panel.message = "新しい保管庫の名前と保存先を指定してください。既存のファイルは上書きしません。"
        panel.nameFieldStringValue = "保管庫.age"
        chooseURL(panel) { [weak self] target in
            // パネルの表示中に自動ロックや取り消しがあれば作らない。
            guard let self, self.creatingVault, !self.busy, self.document == nil else { return }
            self.creatingVault = false
            self.createVault(at: target, password: password)
        }
    }

    /// 空の保管庫を暗号化して新しいファイルに書き、開いた状態にする。失敗したときは以前の状態を保つ。
    func createVault(at target: URL, password: String) {
        guard document == nil, !busy, Self.newPassphraseProblem(password, confirmation: password) == nil else { return }
        let secret = Data(password.utf8)
        let write = writeArchive
        busy = true
        busyMessage = "保管庫を作っています"
        let resume = makeResumeKey()
        Task {
            defer { finishBusy() }
            do {
                let (created, digest, synced) = try await Task.detached(priority: .userInitiated) {
                    let created = try VaultDocument.empty()
                    let cipher = try VaultCodec.transform(2, created.serialized(), secret)
                    let synced = try write(cipher, target, nil, false).synced
                    return (created, SHA256.hash(data: cipher), synced)
                }.value
                url = target
                selectedKind = nil
                document = created
                version = digest
                key = secret
                resumeKey = resume
                shelf = .items
                selection = nil
                dirty = !synced
                // 同じ場所に以前あった保管庫の登録が残っていれば消す。消せなくても、新しい保管庫を登録し直すことはしない。
                var removed = true
                do { try enrollments.remove(.personal(target)) } catch { removed = false }
                passphraseVerifiedAt = now()
                refreshEnrollmentState()
                if !synced { fail(VaultError.durability) }
                if !removed {
                    message = (message.map { $0 + "\n" } ?? "") +
                        "この場所に以前あった保管庫の Touch ID の登録を消せませんでした。「ファイル」→「この Mac で Touch ID で開く」で登録を確かめてください。"
                }
            } catch { fail(error) }
        }
    }

    /// removeBackups のときは、変更に成功したら古いパスフレーズで開けるバックアップをすべて消す。
    func changePassphrase(_ password: String, confirmation: String, removeBackups: Bool = false) {
        guard isPersonal, changingPassphrase, !busy, let doc = document, let url, let version,
              passphraseProblem(password, confirmation: confirmation) == nil else { return }
        changingPassphrase = false
        persist(doc, to: url, expected: version, newKey: Data(password.utf8), removeBackups: removeBackups)
    }

    func choose() {
        // 指紋の照合中にパネルを出すと、照合のパネルと重なる。照合は ⌘L で取り消せる。
        guard !busy, !verifyingBiometrics, !screenLocked, !changingPassphrase, !creatingVault, preview == nil, draft == nil, !sheetOpen else { return }
        let panel = NSOpenPanel()
        panel.prompt = "選択"
        panel.message = "Kagitaba の保管庫（AgileDump で書き出したものを含む）を選んでください。"
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let selected = panel.url else { return }
        selectFile(selected)
    }

    /// 起動したときに、既定の保管庫を選ぶ。ファイルがなければ（外付けのドライブを外している、同期が終わっていないなど）何もしない。
    /// 利用者がロックしたわけではないので、自動ロックのあとと同じ扱いにし、Chrome から呼ばれたときの自動で開く処理を妨げない。
    func selectDefault(_ selected: URL) {
        var directory: ObjCBool = false
        guard url == nil, FileManager.default.fileExists(atPath: selected.path, isDirectory: &directory), !directory.boolValue else { return }
        selectFile(selected)
        lockedAutomatically = true
    }

    func selectFile(_ selected: URL) {
        guard canClose() else { return }
        lock()
        url = selected
        selectedKind = nil
        detectKind()
        refreshEnrollmentState()
    }

    /// 選んでいるファイルの先頭を読み、共有用の保管庫か、どの種類の鍵で開くかを見分ける。読めなければ、前の判定を残す。
    private func detectKind() {
        guard let url, let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: SharedVault.headLength) else { return }
        selectedKind = SharedVault.kind(of: head)
    }

    private enum Opened { case personal(VaultDocument), shared(SharedVault, SharedEditing?) }

    /// 編集者として保存するための情報。key は開いた復号用の鍵、member は名簿の自分、signer はこの Mac の署名用の鍵。
    struct SharedEditing: Sendable {
        let key: SharedKey
        let member: SharedMember
        let signer: SharedSigner
        var localKey: String { signer.publicKey.base64EncodedString() }
    }

    /// 名簿で編集者になっていて、最新の世代の editors に、この Mac の署名用の鍵が同じ ID で載っているときだけ編集者として開く。
    /// 署名用の鍵を読めないときは閲覧のみで開く（開けなくはしない）。
    nonisolated private static func editing(_ vault: SharedVault, key: SharedKey, signing: SharedSigningStore) -> SharedEditing? {
        guard let member = vault.members.first(where: { $0.recipient == key.recipient }), member.isEditor,
              let signer = try? signing.load(key),
              vault.latest.editors.contains(SharedEditor(id: member.id, key: signer.publicKey.base64EncodedString())) else { return nil }
        return SharedEditing(key: key, member: member, signer: signer)
    }

    /// 共有用の保管庫を、この Mac の鍵で順に試して復号し、検証する。鍵のファイルは、入力したパスフレーズで開けるものだけを使う。
    /// 同じパスフレーズで開ける鍵が複数あれば、編集者として開ける鍵を選ぶ。開けた鍵の公開鍵が名簿にないときは開かない。
    /// only を渡したとき（Touch ID の登録で開くとき）は、その鍵だけを試す。
    nonisolated private static func openShared(_ ciphertext: Data, passphrase: Data, keys: SharedKeyStore,
                                               signing: SharedSigningStore, only: SharedKey? = nil) throws -> (SharedVault, SharedEditing?) {
        var viewer: SharedVault?
        var stranger = false
        // 種類の違う鍵では開けないので、保管庫と同じ種類の鍵だけを試す。
        guard let kind = SharedVault.kind(of: ciphertext) else { throw SharedVaultError.format }
        let candidates = try keys.keys().filter { $0.kind == kind }
        guard !candidates.isEmpty else {
            throw try kind == .postQuantum && !keys.unlistedFiles().isEmpty ? SharedVaultError.unlistedKey : SharedVaultError.noKeyOfKind(kind)
        }
        for key in candidates where only == nil || key == only {
            guard let identity = try? keys.identity(of: key, passphrase: passphrase),
                  let plain = try? VaultCodec.transform(8, ciphertext, identity) else { continue }
            let vault = try SharedVault(plain)
            guard vault.members.contains(where: { $0.recipient == key.recipient }) else { stranger = true; continue }
            if let editing = editing(vault, key: key, signing: signing) { return (vault, editing) }
            viewer = viewer ?? vault
        }
        if let viewer { return (viewer, nil) }
        throw stranger ? SharedVaultError.notMember : SharedVaultError.noKey
    }

    /// 開いたファイルを、この Mac の記録と照らし合わせる（docs/sharing.md の「信頼」）。記録がなければ、照らし合わせを待つ。
    /// confirmed は、利用者が確認用の文字列の一致を確かめたか。記録は、保存する直前に読み直して判定する
    /// （照らし合わせのあいだに、別の Kagitaba が新しい世代を記録していれば、古い世代で上書きしない）。
    /// 記録と食い違う（巻き戻し、競合、別の履歴）ときは、記録を合わせられるかを調べて、利用者に選んでもらう。
    private func trust(_ vault: SharedVault, editing: SharedEditing?, at url: URL, version digest: SHA256.Digest,
                       confirmed: PendingTrust? = nil, passphrase: Data, resume: Data? = nil) throws {
        // 記録の読み込みから更新までを、保存と同じロックの中で行う。利用者の確認を待つあいだはロックを放す。
        try SharedVaultStorage(root: sharedKeys.root, vaultID: vault.vaultID).locked {
            try trustLocked(vault, editing: editing, at: url, version: digest, confirmed: confirmed, passphrase: passphrase, resume: resume)
        }
    }

    private func trustLocked(_ vault: SharedVault, editing: SharedEditing?, at url: URL, version digest: SHA256.Digest,
                             confirmed: PendingTrust?, passphrase: Data, resume: Data?) throws {
        let record = try sharedTrust.load(vault.vaultID)
        let localKey = editing?.localKey
        if let confirmed, confirmed.replacing != nil || confirmed.reason != nil {
            // 合わせるか照らし合わせ直すかを選んでもらったあいだに、記録が変わっていれば、何もしない。
            guard record == confirmed.replacing else { throw SharedVaultError.recordChanged }
            try sharedTrust.save(vault.vaultID, vault.trustRecord(localKey: localKey))
            return adopt(vault, editing: editing, at: url, version: digest, passphrase: passphrase, resume: resume)
        }
        let decision: SharedTrust
        do { decision = try vault.evaluate(record, localKey: localKey) } catch let error as SharedVaultError {
            // 照らし合わせを終えたあとに記録が変わっていたときは、選び直してもらわずに止める。
            guard confirmed == nil, let record, [.rollback, .conflict, .otherHistory].contains(error.kind) else { throw error }
            // 記録を合わせられるのは、捨てる世代がすべて自分の署名のときだけ。そうでなければ、担当者と照らし合わせ直す。
            let aligned = localKey.map { vault.canAlign(record, localKey: $0) } ?? false
            pendingTrust = PendingTrust(vault: vault, editing: editing, url: url, version: digest, generation: lockRequests,
                                        passphrase: passphrase, replacing: record, reason: error.errorDescription ?? "", aligned: aligned, resume: resume)
            return
        }
        switch decision {
        case .accept(let update):
            if let update { try sharedTrust.save(vault.vaultID, update) }
            adopt(vault, editing: editing, at: url, version: digest, passphrase: passphrase, resume: resume)
        case .firstOpen where confirmed != nil:
            try sharedTrust.save(vault.vaultID, vault.trustRecord(localKey: localKey))
            adopt(vault, editing: editing, at: url, version: digest, passphrase: passphrase, resume: resume)
        case .firstOpen:
            pendingTrust = PendingTrust(vault: vault, editing: editing, url: url, version: digest, generation: lockRequests, passphrase: passphrase,
                                        resume: resume)
        }
    }

    /// 照らし合わせを待っている共有用の保管庫。利用者が選ぶまで、項目を見せない。
    /// - 初めて開く: replacing と reason は nil。担当者の確認用の文字列と照らし合わせる。
    /// - 記録と食い違う: replacing は今の記録、reason は食い違いの説明。aligned なら、照らし合わせずに記録を合わせられる。
    struct PendingTrust {
        let vault: SharedVault
        let editing: SharedEditing?
        let url: URL
        let version: SHA256.Digest
        /// 照らし合わせを始めたときの lockRequests。そのあとにロックの要求があれば開かない。
        let generation: Int
        /// 編集者として開くときに残す、鍵のパスフレーズ。
        let passphrase: Data
        var replacing: SharedTrustRecord? = nil
        var reason: String? = nil

        /// 食い違うときに、記録とファイルの世代と署名者を並べた文字列。ファイルの署名者は、開いたファイルの名簿の名前で示す。
        /// 記録の署名者は、記録したときの名前で示す（まだ信頼していないファイルの名簿で書き換えさせない）。
        var comparison: String? {
            guard let replacing else { return nil }
            let fileSigner = vault.members.first { $0.id == vault.latest.signer }?.name ?? "名簿にない ID \(vault.latest.signer)"
            let recordSigner = replacing.signerName ?? replacing.signer.map { "名前の記録なし、ID \($0)" } ?? "不明"
            return "開いたファイル: 第\(vault.latest.generation)世代（署名: \(fileSigner)、このファイルの名簿による）\n"
                + "この Mac の記録: 第\(replacing.generation)世代（署名: \(recordSigner)）"
        }
        var aligned = false
        /// 「Touch ID で戻る」に使う鍵。編集者として開いたときだけ残す。
        var resume: Data? = nil
        var confirmation: String { vault.confirmation }
    }

    /// 担当者の表示と一致した（記録を合わせるときは、合わせると決めた）ので、この Mac に記録して開く。
    func acceptTrust() {
        guard let pending = pendingTrust, document == nil, url == pending.url, lockRequests == pending.generation else { return }
        pendingTrust = nil
        do {
            try trust(pending.vault, editing: pending.editing, at: pending.url, version: pending.version, confirmed: pending, passphrase: pending.passphrase,
                      resume: pending.resume)
        } catch { fail(error) }
    }

    /// 一致しなかったか、取りやめた。何も記録しない。
    func rejectTrust() {
        guard pendingTrust != nil else { return }
        pendingTrust = nil
        message = "共有保管庫を開くのを取りやめました。担当者に、最新の世代の確認用の文字列を確かめてください。"
    }

    /// 検証と、この Mac の記録との照らし合わせを終えた共有用の保管庫を開いた状態にする。
    /// 編集者のときは、鍵のパスフレーズを key に残す（保存のたびに復号用の鍵を開いて読み戻しに使い、画面ロックからの再開にも使う）。
    /// 閲覧のみのときは、何も残さない（未保存の編集がないので、画面ロックでは保管庫を閉じる）。
    /// resume は「Touch ID で戻る」に使う鍵。編集者のときだけ残す。
    func adopt(_ vault: SharedVault, editing: SharedEditing? = nil, at url: URL, version digest: SHA256.Digest, passphrase: Data = Data(),
               resume: Data? = nil) {
        guard document == nil, self.url == url else { return }
        self.editing = editing
        sharedVault = vault
        selectedKind = vault.keyKind
        shared = SharedVaultInfo(vault, editable: editing != nil)
        document = vault.document
        version = digest
        key = editing == nil ? Data() : passphrase
        resumeKey = editing == nil ? nil : resume
        if editing != nil && vault.latest.editors.count == 1 { message = SharedVaultError.soleEditor.errorDescription }
        selection = nil
    }

    func unlock(_ password: String) {
        guard !verifyingBiometrics, !password.isEmpty else { return }
        open(with: Data(password.utf8), typed: true, resume: makeResumeKey())
    }

    /// 保管庫を復号して開く。typed はパスフレーズを入力したかどうか。入力したなら、登録の期限切れなどがあれば更新するかたずねる。
    /// Touch ID で取り出したときは、enteredAt にそのパスフレーズを最後に入力した日時を渡す。resume は「Touch ID で戻る」に使う鍵。
    /// 戻り値は復号の完了を処理する Task。Touch ID で開くときに、復号まで待つために使う。
    @discardableResult
    /// sharedKey は、共有用の鍵の Touch ID の登録で開くときの、その鍵。
    private func open(with secret: Data, typed: Bool, enteredAt: Date? = nil, resume: Data?, sharedKey: SharedKey? = nil) -> Task<Void, Never>? {
        guard !busy, document == nil, let url else { return nil }
        let generation = lockRequests
        busy = true
        unlocking = true
        busyMessage = "復号しています"
        return Task {
            defer {
                unlocking = false
                finishBusy()
            }
            do {
                let keys = sharedKeys, signing = sharedSigning
                let (opened, digest) = try await Task.detached(priority: .userInitiated) { () throws -> (Opened, SHA256.Digest) in
                    let ciphertext = try VaultFile.read(url)
                    if SharedVault.isShared(ciphertext) {
                        // 個人用の保管庫の Touch ID の登録（同じパスに前にあったファイルのもの）で、共有用の鍵を試さない。
                        guard typed || sharedKey != nil else { throw SharedVaultError.typedOnly }
                        let (vault, editing) = try Self.openShared(ciphertext, passphrase: secret, keys: keys, signing: signing, only: sharedKey)
                        return (.shared(vault, editing), SHA256.hash(data: ciphertext))
                    }
                    // 共有用の鍵の登録で、個人用の保管庫を復号しない（選んだあとにファイルが差し替えられたときなど）。
                    guard sharedKey == nil else { throw SharedVaultError.typedOnly }
                    let plain = try VaultCodec.transform(1, ciphertext, secret)
                    return (.personal(try VaultDocument(plain)), SHA256.hash(data: ciphertext))
                }.value
                // 復号のあいだにロックの要求や保管庫の切り替えがあれば、開かない。
                guard lockRequests == generation, self.url == url else { return }
                guard case .personal(let loaded) = opened else {
                    if case .shared(let vault, var editing) = opened {
                        // バックアップや作業控えのフォルダにあるファイルは、共有フォルダの保管庫ではないので、閲覧のみで開く。
                        if SharedVaultStorage(root: sharedKeys.root, vaultID: vault.vaultID).contains(url) { editing = nil }
                        try trust(vault, editing: editing, at: url, version: digest, passphrase: secret, resume: resume)
                    }
                    return
                }
                document = loaded
                version = digest
                key = secret
                resumeKey = resume
                selection = nil   // 開いた直後は項目を選ばず、どの項目の中身も見せない
                if typed {
                    confirmTypedPassphrase()
                } else {
                    // Touch ID で開けたので、前に開けなかったときの更新の問いは要らない。
                    pendingRenewals[url] = nil
                    passphraseVerifiedAt = enteredAt
                }
            } catch {
                guard lockRequests == generation, self.url == url else { return }
                // ロックしているあいだに、鍵の種類が切り替わった保管庫が同期されていることがある。
                detectKind()
                refreshEnrollmentState()
                // 登録したパスフレーズで開けなくても登録は消さない。パスフレーズで開いたときに、更新するかたずねる。
                if sharedKey != nil, case SharedVaultError.noKey = error {
                    message = Self.sharedEnrollmentUnusable
                } else if !typed, case VaultError.unlock = error {
                    pendingRenewals[url] = .unusable
                    message = "登録したパスフレーズでは開けませんでした。保管庫のパスフレーズを入力してください。開いたあとで、登録を更新するかたずねます。"
                } else {
                    fail(error)
                }
            }
        }
    }

    func save(asCopy: Bool) {
        guard canModify, isPersonal || !asCopy, !busy, !screenLocked, !changingPassphrase, preview == nil, draft == nil, !sheetOpen, document != nil, let currentURL = url else { return }
        var target = currentURL
        if asCopy {
            let panel = NSSavePanel()
            panel.title = "保管庫を別名で保存"
            panel.message = "新しいファイル名を指定してください。保存後はそのファイルを編集します。"
            panel.directoryURL = currentURL.deletingLastPathComponent()
            panel.nameFieldStringValue = currentURL.deletingPathExtension().lastPathComponent + "-copy.age"
            guard panel.runModal() == .OK, let chosen = panel.url else { return }
            target = chosen
        }
        // パネルの表示中に自動ロックやロックが起きていれば保存しない。
        guard canModify, !busy, !screenLocked, url == currentURL, let doc = document else { return }
        if isPersonal { persist(doc, to: target, expected: asCopy ? nil : version) } else { persistShared(doc) }
    }

    private func persist(_ doc: VaultDocument, to destination: URL, expected: SHA256.Digest?, newKey: Data? = nil, removeBackups: Bool = false) {
        guard canModify, isPersonal else { return }
        let secret = newKey ?? key
        let write = writeArchive
        busy = true
        busyMessage = "暗号化して保存しています"
        Task {
            defer { finishBusy() }
            do {
                let (digest, outcome) = try await Task.detached(priority: .userInitiated) {
                    let cipher = try VaultCodec.transform(2, doc.serialized(), secret)
                    let outcome = try write(cipher, destination, expected, removeBackups)
                    return (SHA256.hash(data: cipher), outcome)
                }.value
                let synced = outcome.synced
                var staleEnrollment = false
                if expected == nil {
                    // 別名保存では新しい場所の保管庫になる。その場所に以前の登録が残っていれば消す。
                    do { try enrollments.remove(.personal(destination)) } catch { staleEnrollment = true }
                }
                url = destination
                version = digest
                dirty = !synced
                refreshEnrollmentState()
                if let newKey {
                    key.resetBytes(in: 0..<key.count)
                    key = newKey
                    // 登録の更新を先にたずねる。知らせを先に出すと、アラートと重なって入力が知らせのほうに移る。
                    message = nil
                    confirmTypedPassphrase(changed: true)
                    let enrollmentNotes = message
                    let backups = VaultFile.backupDirectoryName(for: destination.lastPathComponent)
                    message = !synced ? "新しいパスフレーズで保管庫を更新しましたが、ディスクとの同期に失敗しました。別名で保存して確認してください。" +
                        (removeBackups ? "古いバックアップは削除していません。" : "") :
                        !removeBackups ? "パスフレーズを変更しました。" :
                        outcome.backupsLeft ? "パスフレーズを変更しましたが、古いバックアップを削除しきれませんでした。Finder で「\(backups)」と、保管庫と同じフォルダの「.kagitaba-」で始まる隠しファイルを確かめてください。" :
                        "パスフレーズを変更し、古いバックアップを削除しました。"
                    if let enrollmentNotes { appendMessage(enrollmentNotes) }
                } else if !synced {
                    fail(VaultError.durability)
                }
                if staleEnrollment {
                    message = (message.map { $0 + "\n" } ?? "") +
                        "この場所に以前あった保管庫の Touch ID の登録を消せませんでした。「ファイル」→「この Mac で Touch ID で開く」で登録を確かめてください。"
                }
            } catch { fail(error) }
        }
    }

    /// 共有用の保管庫を、次の世代として署名し、名簿の全員の公開鍵で暗号化して保存する（docs/sharing.md の「保存と競合」）。
    /// 本体を置き換える前に、この Mac の記録が編集の基にした世代のままかを確かめる。置き換えたあとは、読み戻して
    /// 自分の鍵で復号し、組み立てた中身と同じかを確かめてから、記録を進める。確かめられなければ記録を進めない。
    /// roster を渡すと、名簿と編集者を変えた世代にする。done は保存できたときに出す文面。
    /// 保存のあと、この Mac が編集者のままかを判定し直す。自分の署名用の鍵を入れ替えたときは閲覧のみに切り替わる。
    /// switching を渡すと、量子耐性の鍵に切り替える世代にする。署名は今の鍵で行い、読み戻しと次の保存からは新しい鍵を使う。
    private func persistShared(_ doc: VaultDocument, roster: ValidatedRoster? = nil, switching: SharedSwitch? = nil,
                               done: ((SharedVault) -> String)? = nil) {
        guard let editing, let vault = sharedVault, let url, let version else { return }
        let passphrase = switching?.passphrase ?? key, myKey = switching?.key ?? editing.key
        let keys = sharedKeys, trustStore = sharedTrust, signing = sharedSigning
        let storage = SharedVaultStorage(root: sharedKeys.root, vaultID: vault.vaultID)
        busy = true
        busyMessage = "署名して保存しています"
        Task {
            defer {
                finishBusy()
                if switching != nil { closeIfReplaced() }
            }
            do {
                let (next, nextEditing, digest, synced) = try await Task.detached(priority: .userInitiated) {
                    let identity = try keys.identity(of: myKey, passphrase: passphrase)
                    let plain = try vault.appending(content: doc.sharedContent(), roster: roster, signer: editing.member.id, sign: editing.signer.sign)
                    // 復号した保管庫の上限（docs/format.md）。管理用の行と履歴も含めて確かめる。
                    guard plain.count <= 255 * 1024 * 1024 else { throw VaultError.attachmentCapacity }
                    let next = try SharedVault(plain)
                    let nextEditing = Self.editing(next, key: myKey, signing: signing)
                    let cipher = try VaultCodec.transform(7, plain, SharedVault.recipientList(next.members))
                    // 切り替えでは、本体を置き換える前に、新しい鍵で開けて、続けて編集できることを確かめる。
                    // 置き換えたあとで失敗すると、担当者が保管庫を開けなくなるか、編集者がいなくなる。
                    if switching != nil {
                        guard nextEditing != nil else { throw SharedVaultError.noSigner }
                        guard try keys.keys().contains(myKey) else { throw SharedVaultError.unlistedKey }
                        guard (try? VaultCodec.transform(8, cipher, identity)) == plain else { throw VaultError.seal }
                    }
                    // check と commit は同じロックの中で呼ばれるので、check で確かめた記録を commit でも使う。
                    var previous: SharedTrustRecord?
                    let outcome = try VaultFile.writeShared(cipher, to: url, expected: version, storage: storage, check: {
                        previous = try trustStore.load(vault.vaultID)
                        guard previous?.digest == vault.latest.digest else { throw SharedVaultError.staleRecord }
                    }, commit: { written in
                        guard written == cipher, (try? VaultCodec.transform(8, written, identity)) == plain else { throw SharedVaultError.readBack }
                        try trustStore.save(vault.vaultID, next.savedTrustRecord(localKey: nextEditing?.localKey, previous: previous, from: vault))
                    })
                    return (next, nextEditing, SHA256.hash(data: cipher), outcome.synced)
                }.value
                // 置き換えたが同期できなかったときは、記録を進めていない（commit を呼ばない）ので、開いている世代も替えない。
                guard synced else { return fail(VaultError.sharedDurability) }
                sharedVault = next
                document = doc
                self.version = digest
                dirty = false
                self.editing = nextEditing
                shared = SharedVaultInfo(next, editable: nextEditing != nil)
                if let switching {
                    key.resetBytes(in: 0..<key.count)
                    key = switching.passphrase
                    selectedKind = next.keyKind
                    refreshEnrollmentState()
                }
                var text = done?(next) ?? ""
                if nextEditing == nil {
                    // 編集者でなくなった。保存と再開に使う鍵のパスフレーズと、「Touch ID で戻る」の鍵を残さない。
                    key = Data()
                    resumeKey = nil
                    let listed = next.latest.editors.contains(SharedEditor(id: editing.member.id, key: editing.localKey))
                    text += (text.isEmpty ? "保存しました。" : "") + (listed
                        ? "この Mac の署名用の鍵を読み込めないので、この Mac では閲覧だけができます。"
                        : "この Mac の署名用の鍵は名簿から外れたので、この Mac では閲覧だけができます。")
                }
                if !text.isEmpty { message = text }
            } catch VaultError.conflict {
                fail(roster == nil ? SharedVaultError.staleRecord : SharedVaultError.staleRoster)
            } catch SharedVaultError.staleRecord where roster != nil {
                fail(SharedVaultError.staleRoster)
            } catch VaultError.busy where roster != nil {
                fail(SharedVaultError.rosterBusy)
            } catch VaultError.backup {
                fail(SharedVaultError.backup)
            } catch { fail(error) }
        }
    }

    /// 切り替えの保存で本体を置き換えたあとに失敗したとき、保管庫を閉じて、新しい鍵で開き直してもらう。
    /// 開いたままだと、古い鍵と古い世代で編集を続けられてしまう。名簿を変えるときは未保存の編集がないので、閉じても失うものはない。
    private func closeIfReplaced() {
        guard let vault = sharedVault, vault.keyKind == .x25519 else { return }
        detectKind()
        guard selectedKind == .postQuantum else { return }
        let reason = message
        lock()
        message = (reason.map { $0 + "\n" } ?? "") + "ファイルは量子耐性の鍵で暗号化されています。新しい鍵のパスフレーズで開き直してください。"
    }

    /// 「メンバーを変更…」と「バックアップから項目を取り込む…」のシート。どちらも確定すると、すぐ新しい世代として保存する。
    enum SharedOperation: Equatable { case members, backups, personal }
    @Published private(set) var sharedOperation: SharedOperation?
    /// 取り込み元として検証を終えたバックアップ。検索や Chrome への入力には使わない。
    @Published private(set) var backupSource: SharedVault?
    /// シートを出したときの lockRequests。そのあとにロックの要求があれば確定しない。
    private var operationRequest: Int?

    /// 未保存の編集があるときは始めない。名簿の変更や取り込みと、項目の編集を同じ世代に混ぜないため（docs/sharing.md）。
    var canChangeShared: Bool {
        editing != nil && sharedVault != nil && document != nil && !dirty && draft == nil && !busy && !screenLocked
            && !verifyingBiometrics && preview == nil && !sheetOpen && sharedOperation == nil && !showingMembers
    }

    func beginSharedOperation(_ operation: SharedOperation) {
        guard canChangeShared else { return }
        operationRequest = lockRequests
        sharedOperation = operation
        // 承認のパネルや、承認を終えて受け取りを待つ要求を取り消す。
        vaultGeneration &+= 1
    }

    func endSharedOperation() {
        sharedOperation = nil
        importProblem = nil
        backupSource = nil
        personalImportURL = nil
        personalSource = nil
        operationRequest = nil
    }

    private func operationValid(_ operation: SharedOperation) -> Bool {
        sharedOperation == operation && operationRequest == lockRequests && !busy && !dirty && draft == nil && editing != nil
    }

    /// 名簿の自分の ID。編集者として開いているときだけ。
    var sharedMemberID: String? { editing?.member.id }

    /// 今の名簿を、編集用の形で返す。
    func rosterForEditing() -> SharedRoster? { sharedVault.map { SharedRoster($0) } }

    /// 量子耐性の鍵に切り替えるときの、担当者の新しい鍵。パスフレーズで開けることと、署名用の鍵で署名できることを確かめてある。
    struct SharedSwitch: Sendable {
        let key: SharedKey
        let passphrase: Data
        let signingKey: Data
    }

    /// 切り替え先に選べる、署名用の鍵のある量子耐性の鍵。
    func keysForSwitching() -> [SharedKey] { keysForCreatingShared().filter { $0.kind == .postQuantum } }

    /// 切り替え先の鍵を確かめる。名簿の編集中に確かめ、パスフレーズの誤りで、集めた公開鍵の入力がむだにならないようにする。
    func prepareSwitch(to key: SharedKey, passphrase: String) async throws -> SharedSwitch {
        let secret = Data(passphrase.utf8), keys = sharedKeys, signing = sharedSigning
        return try await Task.detached(priority: .userInitiated) {
            do { _ = try keys.identity(of: key, passphrase: secret) } catch VaultError.unlock { throw SharedVaultError.wrongKeyPassphrase }
            guard let signer = try signing.load(key) else { throw SharedVaultError.noSigner }
            let message = Data("Kagitaba signing key check".utf8)
            guard let signature = try? P256.Signing.ECDSASignature(rawRepresentation: signer.sign(message)),
                  let publicKey = try? P256.Signing.PublicKey(x963Representation: signer.publicKey),
                  publicKey.isValidSignature(signature, for: message) else { throw SharedSigningError.sign }
            return SharedSwitch(key: key, passphrase: secret, signingKey: signer.publicKey)
        }.value
    }

    /// 名簿の変更を確かめて保存する。確かめられなければ、その理由を返す（シートは閉じない）。
    /// 量子耐性の鍵に切り替えるときは、自分の新しい鍵を switching に渡す。
    func commitRoster(_ roster: SharedRoster, switching: SharedSwitch? = nil) -> String? {
        guard operationValid(.members), let editing, let vault = sharedVault, let doc = document else { return nil }
        do {
            let validated = try roster.validated(against: vault, signerID: editing.member.id, signerKey: editing.signer.publicKey,
                                                 newKey: switching?.key)
            let paused = roster.needsSavePause(from: SharedRoster(vault), me: editing.member.id)
            endSharedOperation()
            persistShared(doc, roster: validated, switching: switching) { next in
                (switching == nil ? "名簿を変更し、" : "量子耐性の鍵に切り替え、")
                    + "第\(next.latest.generation)世代を保存しました。"
                    + (paused && next.latest.editors.contains { $0.id != editing.member.id }
                        ? "同期が終わったら、ほかの編集者に開き直してもらい、確認用の文字列（\(next.confirmation)）が一致してから、保存を再開してもらってください。"
                        : "この保管庫を初めて開く人には、確認用の文字列（\(next.confirmation)）を対面か通話で伝えてください。")
                    + (next.latest.editors.count == 1 ? (SharedVaultError.soleEditor.errorDescription ?? "") : "")
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// この Mac にある、開いている共有用の保管庫のバックアップの名前。新しい順。
    func sharedBackupNames() -> [String] {
        guard let vault = sharedVault else { return [] }
        do { return try SharedVaultStorage(root: sharedKeys.root, vaultID: vault.vaultID).listBackups() } catch {
            message = error.localizedDescription
            return []
        }
    }

    /// バックアップを開くのに選べる鍵。鍵を入れ替える前のバックアップは、そのときの鍵でないと開けない。
    var backupKeys: [SharedKey] { (try? sharedKeys.keys()) ?? [] }
    /// 開いている保管庫に使っている、自分の復号用の鍵。
    var currentSharedKey: SharedKey? { editing?.key }

    /// バックアップを自分の鍵で開き、今の履歴の途中の世代であることを確かめて、取り込み元にする。この Mac の記録は変えない。
    /// old には、鍵を入れ替える前のバックアップを開く鍵とパスフレーズを渡す。省けば、保管庫を開いている鍵を使う。
    func loadBackup(_ name: String, old: (key: SharedKey, passphrase: String)? = nil) {
        guard operationValid(.backups), let editing, let vault = sharedVault else { return }
        let backupKey = old?.key ?? editing.key, passphrase = old.map { Data($0.passphrase.utf8) } ?? key
        let keys = sharedKeys, trustStore = sharedTrust, generation = lockRequests
        let storage = SharedVaultStorage(root: sharedKeys.root, vaultID: vault.vaultID)
        importProblem = nil
        busy = true
        busyMessage = "バックアップを確かめています"
        Task {
            defer { finishBusy() }
            do {
                let backup = try await Task.detached(priority: .userInitiated) { () throws -> SharedVault in
                    let cipher = try storage.readBackup(name)
                    guard let identity = try? keys.identity(of: backupKey, passphrase: passphrase),
                          let plain = try? VaultCodec.transform(8, cipher, identity) else { throw SharedVaultError.backupKey }
                    let backup = try SharedVault(plain)
                    try vault.validateBackup(backup)
                    // 開いている世代が、この Mac の記録と同じであること（ほかの Kagitaba が記録を進めていないこと）。
                    guard try trustStore.load(vault.vaultID)?.digest == vault.latest.digest else { throw SharedVaultError.recordChanged }
                    return backup
                }.value
                guard lockRequests == generation, sharedOperation == .backups else { return }
                backupSource = backup
            } catch {
                // 取りやめた操作の失敗は出さない。
                guard lockRequests == generation, sharedOperation == .backups else { return }
                importProblem = error.localizedDescription
            }
        }
    }

    /// 取り込みのシートに出す失敗の理由。
    @Published private(set) var importProblem: String?

    /// 選んだ項目と添付を、新しい ID で今の項目の後ろに足し、今の名簿で新しい世代として保存する。
    func importFromBackup(_ selections: [ImportSelection]) {
        guard operationValid(.backups), let source = backupSource else { return }
        commitImport(.backups, from: source.document, selections: selections, mode: .backup,
                     unchanged: { [weak self] in self?.backupSource?.latest.digest == source.latest.digest }) { result, next in
            "バックアップの第\(source.latest.generation)世代から\(result.addedRows.count)件の項目を取り込み、第\(next.latest.generation)世代を保存しました。"
        }
    }

    /// 個人用の保管庫からの取り込みの元。共有用の保管庫とは別にメモリで開き、検索や Chrome への入力には使わない。
    struct PersonalImportSource {
        let url: URL
        let document: VaultDocument
        /// 読み込みごとに振る識別子。選び直したあとに、前の読み込みの選択で取り込まない。
        let id = UUID()
    }
    /// 選んだ個人用の保管庫。パスフレーズを入力して開くまでは、中身を持たない。
    @Published private(set) var personalImportURL: URL?
    @Published private(set) var personalSource: PersonalImportSource?

    /// 取り込み元の個人用の保管庫を選ぶ。
    func choosePersonalImport() {
        guard operationValid(.personal) else { return }
        let panel = NSOpenPanel()
        panel.prompt = "選ぶ"
        panel.message = "取り込み元の個人用の保管庫を選んでください。個人用の保管庫は変わりません。"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.resolvesAliases = false
        chooseURL(panel) { [weak self] chosen in self?.selectPersonalImport(chosen) }
    }

    func selectPersonalImport(_ chosen: URL) {
        guard operationValid(.personal) else { return }
        personalSource = nil
        importProblem = nil
        personalImportURL = chosen
    }

    /// 選んだ個人用の保管庫を、入力したパスフレーズで開く。Touch ID の登録は使わず、作りも消しもしない。
    /// 開いている保管庫のパスフレーズ、記録、参照履歴は変えない。
    func loadPersonalImport(_ password: String) {
        guard operationValid(.personal), let target = personalImportURL, !password.isEmpty else { return }
        guard target.standardizedFileURL != url?.standardizedFileURL else { importProblem = SharedVaultError.sameVault.errorDescription; return }
        let secret = Data(password.utf8), generation = lockRequests
        importProblem = nil
        busy = true
        busyMessage = "個人用の保管庫を復号しています"
        Task {
            defer { finishBusy() }
            do {
                let document = try await Task.detached(priority: .userInitiated) { () throws -> VaultDocument in
                    let cipher = try VaultFile.read(target)
                    guard !SharedVault.isShared(cipher) else { throw SharedVaultError.personalOnly }
                    return try VaultDocument(try VaultCodec.transform(1, cipher, secret))
                }.value
                guard lockRequests == generation, sharedOperation == .personal, personalImportURL == target else { return }
                personalSource = PersonalImportSource(url: target, document: document)
            } catch {
                guard lockRequests == generation, sharedOperation == .personal else { return }
                if case VaultError.unlock = error {
                    importProblem = "復号できません。個人用の保管庫のパスフレーズとファイルを確認してください。"
                } else {
                    importProblem = error.localizedDescription
                }
            }
        }
    }

    /// 個人用の保管庫で選んだ項目と添付を、共有を許したキーだけで組み立て直して足し、今の名簿で新しい世代として保存する。
    func importFromPersonal(_ selections: [ImportSelection]) {
        guard operationValid(.personal), let source = personalSource else { return }
        commitImport(.personal, from: source.document, selections: selections, mode: .personal(at: Int(now().timeIntervalSince1970)),
                     unchanged: { [weak self] in self?.personalSource?.id == source.id }) { result, next in
            "「\(source.url.deletingPathExtension().lastPathComponent)」から\(result.addedRows.count)件の項目と\(result.attachmentCount)件の添付を取り込み、第\(next.latest.generation)世代を保存しました。"
        }
    }

    /// 取り込みの共通の処理。取り込む行の組み立ては大きくなりうるので、メインスレッドの外で行う（そのあいだも自動ロックを受け付ける）。
    /// 組み立てのあいだに、ロック、操作の取りやめ、取り込み元の選び直し、保管庫の世代の変化があれば保存しない。
    private func commitImport(_ operation: SharedOperation, from source: VaultDocument, selections: [ImportSelection], mode: ImportMode,
                              unchanged: @escaping () -> Bool, done: @escaping (ImportResult, SharedVault) -> String) {
        guard operationValid(operation), let doc = document, let vault = sharedVault, !selections.isEmpty else { return }
        let generation = lockRequests
        importProblem = nil
        busy = true
        busyMessage = "項目を取り込んでいます"
        Task {
            let result: ImportResult
            do {
                result = try await Task.detached(priority: .userInitiated) { () throws -> ImportResult in
                    let result = try doc.importing(from: source, selections: selections, mode: mode)
                    // 保存する前に、管理用の行と履歴を含めた大きさの見込みを確かめ、選び直せるようにする。
                    let estimate = try result.document.sharedContent().count + vault.headerLine.count + vault.signedLines.count
                        + SharedVault.recipientList(vault.members).count + 64 * 1024
                    guard estimate <= 255 * 1024 * 1024 else { throw VaultError.attachmentCapacity }
                    return result
                }.value
            } catch {
                finishBusy()
                // 取りやめた操作や、選び直す前の取り込み元の失敗は出さない。
                if lockRequests == generation, sharedOperation == operation, unchanged() { importProblem = error.localizedDescription }
                return
            }
            finishBusy()
            guard lockRequests == generation, sharedOperation == operation, unchanged(), sharedVault?.latest.digest == vault.latest.digest else { return }
            endSharedOperation()
            persistShared(result.document) { next in done(result, next) }
        }
    }

    /// 自分の鍵（パスフレーズを入力して開けたもの）と署名用の鍵で、編集者1人だけの空の共有用の保管庫を作って開く。
    /// 保存先は NSSavePanel で選ぶ。この Mac で作って読み戻した第1世代なので、担当者との照らし合わせは要らない。
    var canCreateShared: Bool { !busy && !screenLocked && !verifyingBiometrics && !creatingVault && !creatingShared && draft == nil && !sheetOpen }
    var canSaveWorkingCopy: Bool { editing != nil && dirty && !busy && !screenLocked && draft == nil }

    /// 作成のシートを出したときの lockRequests。そのあとにロックの要求があれば作らない。
    private var createRequest: Int?
    func beginCreateShared() {
        guard canCreateShared else { return }
        createRequest = lockRequests
        creatingShared = true
    }
    func cancelCreateShared() { creatingShared = false }

    /// 署名用の鍵のある、この Mac の鍵。「共有保管庫を作る…」で選べる鍵。勧める量子耐性の鍵を先に並べる。
    func keysForCreatingShared() -> [SharedKey] {
        let keys = ((try? sharedKeys.keys()) ?? []).filter { (try? sharedSigning.load($0)) != nil }
        return keys.filter { $0.kind == .postQuantum } + keys.filter { $0.kind == .x25519 }
    }

    func createSharedVault(key sharedKey: SharedKey, passphrase: String, name: String, email: String) {
        creatingShared = false
        guard createRequest == lockRequests, !busy, !screenLocked, !passphrase.isEmpty, canClose() else { return }
        createRequest = nil
        do { try SharedMemberInvitation.validateContact(name: name, email: email) } catch { return fail(error) }
        let secret = Data(passphrase.utf8)
        let keys = sharedKeys, signing = sharedSigning, trustStore = sharedTrust, root = sharedKeys.root
        let panel = NSSavePanel()
        panel.title = "共有保管庫を作る"
        panel.message = "共有フォルダ（Dropbox など）の中に、新しいファイル名を指定してください。"
        panel.nameFieldStringValue = "共有保管庫.age"
        guard panel.runModal() == .OK, let target = panel.url else { return }
        lock()
        url = target
        selectedKind = sharedKey.kind
        refreshEnrollmentState()
        let generation = lockRequests
        busy = true
        busyMessage = "共有保管庫を作っています"
        Task {
            defer { finishBusy() }
            do {
                let (vault, editing, digest, synced) = try await Task.detached(priority: .userInitiated) { () throws -> (SharedVault, SharedEditing, SHA256.Digest, Bool) in
                    let identity = try keys.identity(of: sharedKey, passphrase: secret)
                    guard let signer = try signing.load(sharedKey) else { throw SharedVaultError.noSigner }
                    let member = SharedMember(id: VaultDocument.makeID(), name: name, email: email, role: "editor", recipient: sharedKey.recipient)
                    let plain = try SharedVault.create(member: member, editorKey: signer.publicKey, sign: signer.sign)
                    let vault = try SharedVault(plain)
                    let editing = SharedEditing(key: sharedKey, member: member, signer: signer)
                    let cipher = try VaultCodec.transform(7, plain, Data(sharedKey.recipient.utf8))
                    let outcome = try VaultFile.writeShared(cipher, to: target, expected: nil, storage: SharedVaultStorage(root: root, vaultID: vault.vaultID),
                                              check: {}, commit: { written in
                        guard written == cipher, (try? VaultCodec.transform(8, written, identity)) == plain else { throw SharedVaultError.readBack }
                        try trustStore.save(vault.vaultID, vault.trustRecord(localKey: editing.localKey))
                    })
                    return (vault, editing, SHA256.hash(data: cipher), outcome.synced)
                }.value
                guard lockRequests == generation, url == target else { return }
                guard synced else { return fail(VaultError.sharedDurability) }
                adopt(vault, editing: editing, at: target, version: digest, passphrase: secret, resume: makeResumeKey())
            } catch {
                guard lockRequests == generation, url == target else { return }
                fail(error)
            }
        }
    }

    /// 共有用の保管庫の未保存の編集を、鍵のパスフレーズで暗号化した個人用の保管庫（スキーマ 2）として、共有フォルダの外に書き出す。
    /// 保存が競合で止まったときに、開き直す前に編集を残すために使う。書き出したファイルは「保管庫を開く…」で開ける。
    func saveWorkingCopy() {
        guard canSaveWorkingCopy, let doc = document, let vault = sharedVault else { return }
        let passphrase = key, write = writeArchive
        let storage = SharedVaultStorage(root: sharedKeys.root, vaultID: vault.vaultID)
        busy = true
        busyMessage = "作業控えを書き出しています"
        Task {
            defer { finishBusy() }
            do {
                let target = try await Task.detached(priority: .userInitiated) { () throws -> URL in
                    try storage.prepare(backups: false)
                    let formatter = DateFormatter()
                    formatter.locale = Locale(identifier: "en_US_POSIX")
                    formatter.dateFormat = "yyyyMMdd-HHmmss"
                    let target = storage.directory.appendingPathComponent("作業控え-\(formatter.string(from: Date())).age")
                    guard try write(VaultCodec.transform(2, doc.serialized(), passphrase), target, nil, false).synced else {
                        throw VaultError.durability
                    }
                    return target
                }.value
                message = "作業控えを書き出しました。「保管庫を開く…」で、自分の鍵のパスフレーズを入力して開けます。"
                reveal(target)
            } catch { fail(error) }
        }
    }

    /// new に種類を渡すと、その雛形で新しい項目を作る下書きを開く。保管庫には適用するまで足さない。
    /// reveal には、項目の表示で「値を表示」を入れているかを渡す。入れていれば、編集のシートも値を表示した状態で始める。
    func startEdit(new template: ItemTemplate? = nil, raw: Bool = false, reveal: Bool = false) {
        guard canModify, !busy, !screenLocked, !changingPassphrase, preview == nil, draft == nil, !sheetOpen, let doc = document else { return }
        do {
            if let template {
                let details = String(decoding: try JSONSerialization.data(withJSONObject: template.details), as: UTF8.self)
                draft = Draft(row: nil, template: template, title: "", website: "", details: details, rawMode: false)
            } else if let entry = current, entry.editable {
                draft = Draft(row: entry.id, title: entry.title, website: entry.website, details: try doc.details(entry.id), rawMode: raw,
                              loginOrigins: entry.loginOrigins, uuid: entry.uuid, attachments: doc.linkedAttachments[entry.id] ?? [])
                draft?.reveal = reveal
            }
        } catch { fail(error) }
    }

    /// シートのボタンから出すパネルと確認は、手前のウインドウのシートとして出す。
    /// シートのボタンから runModal で出すと、パネルを動かしたあとに操作を受け付けなくなる。
    /// 出している間もロックの要求が届くので、閉じたあとは、要求が無かった場合だけ続きを行う。
    /// 確認に続けてパネルを出すときは、確認を出したウインドウを window に渡す。
    private func presentSheet(_ sheet: NSWindow, on window: NSWindow?, begin: (NSWindow, @escaping (NSApplication.ModalResponse) -> Void) -> Void,
                                        then: @escaping (NSApplication.ModalResponse, NSWindow) -> Void) {
        guard modalSheet == nil, let window = window ?? NSApp?.keyWindow else { return }
        let generation = lockRequests
        modalSheet = sheet
        begin(window) { [weak self] response in
            guard let self else { return }
            guard self.modalSheet === sheet else { return }
            self.modalSheet = nil
            guard generation == self.lockRequests else { return }
            then(response, window)
        }
    }

    private func chooseURL(_ panel: NSSavePanel, on window: NSWindow? = nil, then: @escaping (URL) -> Void) {
        presentSheet(panel, on: window, begin: { panel.beginSheetModal(for: $0, completionHandler: $1) }) { response, _ in
            if response == .OK, let url = panel.url { then(url) }
        }
    }

    private func confirmAttachment(_ alert: NSAlert, then: @escaping (NSWindow) -> Void) {
        presentSheet(alert.window, on: nil, begin: { alert.beginSheetModal(for: $0, completionHandler: $1) }) { response, window in
            if response == .alertSecondButtonReturn { then(window) }
        }
    }

    private func dismissSheet() {
        guard let sheet = modalSheet else { return }
        modalSheet = nil
        if let panel = sheet as? NSSavePanel { panel.cancel(nil) } else { sheet.sheetParent?.endSheet(sheet, returnCode: .cancel) }
    }

    func chooseAttachment() {
        guard canModify, !busy, !screenLocked, let draft, let document else { return }
        do { try document.checkAttachmentParent(draft.uuid, row: draft.row) }
        catch { draft.error = error.localizedDescription; return }
        let panel = NSOpenPanel()
        panel.prompt = "追加"
        panel.message = "4 MiB 以下のファイルを 1 つ選んでください。"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.resolvesAliases = false
        chooseURL(panel) { [weak self] url in
            guard let self, self.draft === draft else { return }
            self.readAttachment(url)
        }
    }

    func readAttachment(_ url: URL) {
        guard canModify, !busy, !screenLocked, let draft, let document else { return }
        let generation = lockRequests
        busyMessage = "添付ファイルを読み込んでいます"
        busy = true
        Task {
            defer { finishBusy() }
            do {
                let file = try await AttachmentFile.read(url, parent: draft.uuid)
                guard canModify, lockRequests == generation, self.draft === draft else { return }
                try draft.addAttachment(file, in: document, at: now())
            } catch {
                guard canModify, lockRequests == generation, self.draft === draft else { return }
                draft.error = (error as? VaultError ?? .unreadable).localizedDescription
            }
        }
    }

    func confirmRemoval(_ file: VaultAttachment) {
        guard canModify, !busy, !screenLocked, let draft, current?.shelf != .trash, file.source == .vault else { return }
        let alert = NSAlert()
        alert.messageText = "「\(file.name)」を取り除きますか？"
        alert.informativeText = "「変更を適用」で項目から取り除かれます。保存後も、直近 \(VaultFile.backupGenerations) 世代までのバックアップに残ることがあります。"
        alert.addButton(withTitle: "キャンセル")
        alert.addButton(withTitle: "取り除く")
        confirmAttachment(alert) { [weak self] _ in
            guard let self, self.canModify, !self.busy, self.draft === draft else { return }
            draft.removeAttachment(file)
        }
    }

    func exportAttachment(_ file: VaultAttachment) {
        guard readiness == .ready, let entry = current, entry.shelf != .trash,
              let record = document?.previewRecord(file, for: entry) else { return }
        let generation = vaultGeneration
        let alert = NSAlert()
        alert.messageText = "添付ファイルを書き出しますか？"
        alert.informativeText = file.exportWarning
        alert.addButton(withTitle: "キャンセル")
        alert.addButton(withTitle: "書き出す…")
        confirmAttachment(alert) { [weak self] window in
            guard let self, generation == self.vaultGeneration else { return }
            let panel = NSSavePanel()
            panel.prompt = "書き出す"
            panel.message = "既存のファイルは上書きできません。新しい名前を指定してください。"
            panel.nameFieldStringValue = file.suggestedName
            self.chooseURL(panel, on: window) { [weak self] url in
                guard let self, generation == self.vaultGeneration, self.readiness == .ready else { return }
                self.busyMessage = "添付ファイルを書き出しています"
                self.busy = true
                Task {
                    defer { self.finishBusy() }
                    do { try await AttachmentFile.export(record, to: url) }
                    catch VaultError.write { self.message = "添付ファイルを書き出せませんでした。保存先の権限、空き容量、ファイル名を確認してください。" }
                    catch { self.fail(error) }
                }
            }
        }
    }

    /// 項目と添付を文書のコピーで変える。すべて成功したときだけ反映する。
    func apply(_ draft: Draft) throws {
        guard canModify else { throw VaultError.readOnly }
        guard self.draft === draft, !busy, !screenLocked, !changingPassphrase, var doc = document else { throw VaultError.format }
        guard draft.modified else { self.draft = nil; return }
        let row = try draft.editItem(in: &doc, at: now())
        let id = try doc.changeAttachments(for: row, adding: draft.addedAttachments, removing: draft.removedAttachments)
        document = doc
        dirty = true
        if draft.row == nil { shelf = .items; attachmentsOnly = false; search = "" }
        if doc.linkedAttachments[id] == nil { attachmentsOnly = false }
        selection = id
        self.draft = nil
    }

    /// Chrome 拡張機能の承認の画面から、そのオリジンをウェブサイトにした新しいログイン項目の下書きを開く。開いたかどうかを返す。
    /// ウェブサイトは下書きを作ったあとで入れる（編集を始めた時点の値は空）ので、適用すると vault_url と vault_url_confirmed を書き、
    /// Chrome 拡張機能の照合に使われる。保管庫は、利用者が下書きを適用するまで変わらない。
    func startNewLogin(for origin: LoginOrigin) -> Bool {
        guard canModifyFromBrowser, readiness == .ready else { return false }
        startEdit(new: .login)
        guard let draft, draft.row == nil else { return false }
        draft.title = origin.host
        draft.website = origin.text
        return true
    }

    /// Chrome 拡張機能の承認の画面から、一致しなかったオリジンを項目のログイン先に加える。次の保存で確定する。
    /// 本体が秘密を渡せる状態で、行と UUID がそろうときだけ加え、加えたかどうかを返す。
    func addLoginOrigin(_ origin: LoginOrigin, row: Int, uuid: String) -> Bool {
        guard canModifyFromBrowser, readiness == .ready, var doc = document,
              let entry = doc.entries.first(where: { $0.id == row }), entry.uuid == uuid, !entry.loginOriginsBroken else { return false }
        guard !entry.loginOrigins.contains(origin.text) else { return true }
        guard entry.loginOrigins.count < VaultDocument.loginOriginLimit else { return false }
        do {
            try doc.change(row, .init(loginOrigins: entry.loginOrigins + [origin.text]), at: now())
        } catch {
            return false
        }
        document = doc
        dirty = true
        return true
    }

    func setDeleted(_ deleted: Bool) {
        guard canModify, !busy, !screenLocked, !changingPassphrase, let entry = current, entry.editable else { return }
        do {
            try document?.change(entry.id, .init(deleted: deleted), at: now())
            dirty = true
            selection = nil
            // 未確定の最後の1件を決めたら、空の一覧を残さず移動先を表示する。
            if shelf == .undetermined, document?.entries.contains(where: { $0.shelf == .undetermined }) == false {
                shelf = deleted ? .trash : .items
                selection = entry.id
            }
        } catch { fail(error) }
    }

    /// ゴミ箱の項目を、関連する添付とともに保管庫から取り除く。次の保存で確定する。
    func removeFromVault() {
        guard canModify, !busy, !screenLocked, !changingPassphrase, let entry = current, entry.editable, entry.shelf == .trash else { return }
        do {
            try document?.remove(entry.id)
            dirty = true
            selection = nil
            if document?.linkedAttachments.isEmpty == true { attachmentsOnly = false }
        } catch { fail(error) }
    }

    /// 秘密の値をコピーする。一定時間後とロック時に消す。書き込めたかどうかを返す。
    @discardableResult
    func copy(_ value: String) -> Bool {
        guard document != nil, !screenLocked else { return false }
        return clipboard.copy(value)
    }

    /// Kagitaba の操作でクリップボードが書き換わったときに呼ぶ。保管庫を開いているあいだの内容を消去の対象にする。
    func adoptClipboard() {
        if document != nil { clipboard.adoptCurrentContents() }
    }

    var clipboardChangeCount: Int { clipboard.changeCount }

    /// 無操作、スリープ、画面ロックで呼ぶ。未保存の編集があれば画面だけを隠し、なければロックする。
    func requestAutoLock() {
        lockRequests += 1
        creatingShared = false
        endSharedOperation()
        dismissSheet()
        cancelBiometrics()
        clipboard.clear()
        // 別名で保存や新しい保管庫の保存先のパネル、破棄の確認を開いていれば取り消す。
        if NSApp?.modalWindow != nil { NSApp?.abortModal() }
        creatingVault = false
        // 照らし合わせを待っている共有用の保管庫は、復号した中身を持っている。開いていなくても捨てる。
        pendingTrust = nil
        guard document != nil || busy else { return }
        preview = nil
        changingPassphrase = false
        if busy {
            autoLockRequested = true
            screenLocked = document != nil
        } else if dirty || draft != nil {
            // 編集中の欄の値を下書きに確定させる。更新のウインドウなどが前にあっても、すべてのウインドウで確定させる。
            // 取り消しの履歴は消す（下書きは残す）。
            for window in NSApp?.windows ?? [] {
                window.makeFirstResponder(nil)
                window.undoManager?.removeAllActions()
            }
            screenLocked = true
        } else {
            // パスフレーズの変更結果など、秘密を含まない処理結果はロック後も残す。
            let result = message
            lock()
            message = result
            lockedAutomatically = true
        }
    }

    /// 画面だけを隠しているとき、現在のパスフレーズと照合して表示を戻す。
    func resume(_ password: String) {
        guard screenLocked, !busy, !verifyingBiometrics else { return }
        if !password.isEmpty, key.elementsEqual(password.utf8) {
            screenLocked = false
            // 共有用の保管庫の鍵のパスフレーズで、個人用の保管庫の Touch ID の登録を更新しない。
            if isPersonal { confirmTypedPassphrase() }
        } else {
            message = "パスフレーズが一致しません。"
        }
    }

    /// 画面だけを隠しているとき、「Touch ID で戻る」を出すかどうか。
    var canResumeWithBiometrics: Bool {
        screenLocked && !busy && !verifyingBiometrics && resumeKey != nil && biometrics.available()
    }

    /// 画面だけを隠しているとき、指紋で照合して表示を戻す。パスフレーズはメモリにあるので、保存した秘密は使わない。
    /// 照合には、保管庫を開くときに作った鍵を使う。開いたあとに足した指紋では戻れない。
    /// 照合のあいだにロックや自動ロック、保管庫の切り替えがあれば、照合の結果は使わない。
    /// 押したときに Touch ID が使えなくなっていれば（ロックアウトなど）、その理由を知らせる。
    /// 戻り値は照合の完了を処理する Task。試験が完了を待つために使う。
    @discardableResult
    func resumeWithBiometrics() -> Task<Void, Never>? {
        guard screenLocked, !busy, !verifyingBiometrics, document != nil, let target = url, let resumeKey else { return nil }
        let generation = lockRequests
        // Task を始める前に試行を登録し、すぐにロックされても取り消せるようにする。
        let attempt = biometrics.begin("「\(target.lastPathComponent)」の編集に戻る", resumeKey)
        biometricAttempt = attempt
        verifyingBiometrics = true
        return Task {
            let outcome = await attempt.result.value
            guard biometricAttempt === attempt else { return }   // 取り消された照合
            biometricAttempt = nil
            verifyingBiometrics = false
            guard screenLocked, !busy, lockRequests == generation, url == target, document != nil else { return }
            switch outcome {
            case .verified: screenLocked = false
            case .cancelled: break
            case .failed(let reason): message = reason
            }
        }
    }

    /// 「Touch ID で戻る」に使う鍵を作る。Touch ID が使えなければ nil（戻るボタンを出さない）。
    private func makeResumeKey() -> Data? {
        biometrics.available() ? biometrics.makeKey() : nil
    }

    /// 進行中の照合を取り消し、その結果を使わないようにする。
    private func cancelBiometrics() {
        let attempts = (biometricAttempt, unlockAttempt)
        biometricAttempt = nil
        unlockAttempt = nil
        verifyingBiometrics = false
        attempts.0?.cancel()
        attempts.1?.cancel()
    }

    /// ロックした保管庫に「Touch ID で開く」を出すかどうか。
    var canUnlockWithBiometrics: Bool {
        document == nil && url != nil && !busy && !verifyingBiometrics && biometrics.available()
            && (selectedShared ? !sharedUnlockKeys.isEmpty : enrollmentState == .ready)
    }

    /// 選んでいる共有用の保管庫を Touch ID で開くときに使える、登録が期限内の復号用の鍵。個人用の保管庫を選んでいれば空。
    @Published private(set) var sharedUnlockKeys: [SharedKey] = []
    static let sharedEnrollmentUnusable = "Touch ID の登録を使えませんでした。鍵のパスフレーズを入力してください。登録は「自分の鍵を管理…」で更新できます。"
    static let sharedEnrollmentExpired = "鍵の Touch ID の登録に使ったパスフレーズの入力から2週間経ちました。鍵のパスフレーズを入力してください。登録は「自分の鍵を管理…」で更新できます。"

    /// ロックした保管庫を、Touch ID で取り出したパスフレーズで開く。照合のあいだにロック要求や保管庫の切り替えがあれば、その試行を取り消す。
    /// 戻り値は照合の完了を処理する Task。試験が完了を待つために使う。
    @discardableResult
    /// reason はシステムのダイアログに出す文（既定は「「名前」を開く」）。戻り値の Task は、復号を終えるまで待つ。
    /// decrypting は、指紋が通って復号を始めたときに呼ぶ。
    /// 共有用の保管庫では、key（省けば登録した鍵の最初の1つ）の登録だけを使い、同じパスフレーズのほかの鍵は試さない。
    func unlockWithBiometrics(reason: String? = nil, key: SharedKey? = nil, decrypting: @escaping @MainActor () -> Void = {}) -> Task<Void, Never>? {
        guard document == nil, !busy, !verifyingBiometrics, let target = url else { return nil }
        let sharedKey: SharedKey?
        if selectedShared {
            // 鍵を省けるのは、登録した鍵が1つだけのとき。
            guard let chosen = key ?? (sharedUnlockKeys.count == 1 ? sharedUnlockKeys.first : nil), sharedUnlockKeys.contains(chosen) else { return nil }
            sharedKey = chosen
        } else {
            guard key == nil, enrollmentState == .ready else { return nil }
            sharedKey = nil
        }
        let generation = lockRequests
        // 「Touch ID で戻る」の鍵は、指紋を求める前に作る。照合のあいだに足された指紋は、戻るときに通らない。
        let resume = makeResumeKey()
        let attempt = enrollments.begin(sharedKey.map { .sharedKey($0) } ?? .personal(target), reason ?? "「\(target.lastPathComponent)」を開く")
        unlockAttempt = attempt
        verifyingBiometrics = true
        return Task {
            let outcome = await attempt.result.value
            guard unlockAttempt === attempt else { return }   // 取り消された照合
            unlockAttempt = nil
            verifyingBiometrics = false
            guard document == nil, !busy, lockRequests == generation, url == target else { return }
            switch outcome {
            case .verified(let found):
                // 指紋を待つあいだに期限を越えていれば開かない。
                guard Enrollments.isFresh(found.enteredAt, now: now()) else {
                    if sharedKey == nil { pendingRenewals[target] = .expired }
                    message = sharedKey == nil ? EnrollmentStore.expired : Self.sharedEnrollmentExpired
                    refreshEnrollmentState()
                    return
                }
                guard let opening = open(with: found.passphrase, typed: false, enteredAt: found.enteredAt, resume: resume, sharedKey: sharedKey) else { return }
                decrypting()
                await opening.value
            case .cancelled: break
            case .failed(let reason):
                // 属性の日時（表示用）が期限内でも、記録の日時で期限切れと分かることがある。
                if sharedKey != nil {
                    message = reason == EnrollmentStore.expired ? Self.sharedEnrollmentExpired
                        : reason == EnrollmentStore.unusable ? Self.sharedEnrollmentUnusable : reason
                    refreshEnrollmentState()
                    return
                }
                if reason == EnrollmentStore.unusable { pendingRenewals[target] = .unusable }
                if reason == EnrollmentStore.expired { pendingRenewals[target] = .expired }
                message = reason
                refreshEnrollmentState()
            }
        }
    }

    /// Chrome 拡張機能の要求で、target の保管庫を Touch ID で開く。本体を起動してからまだ保管庫を選んでいないときか、
    /// target を自動ロックで閉じたあとに限る（利用者が手動でロックしたあとは、ブラウザの要求で開き直さない）。
    /// 登録があり期限内で、Touch ID が使えるときだけ始める。
    /// 戻り値は、照合と復号を終えたら、target を開けたかどうかを返す Task。始められなければ nil（保管庫は選ばない）。
    /// decrypting は、指紋が通って復号を始めたときに呼ぶ。
    func openForBrowser(_ target: URL, decrypting: @escaping @MainActor () -> Void = {}) -> Task<Bool, Never>? {
        let afterAutoLock = lockedAutomatically && url?.standardizedFileURL == target.standardizedFileURL
        guard url == nil || afterAutoLock, document == nil, !busy, !verifyingBiometrics, biometrics.available(),
              (try? enrollments.enteredAt(.personal(target))).flatMap({ $0 }).map({ Enrollments.isFresh($0, now: now()) }) == true else { return nil }
        if !afterAutoLock { selectFile(target) }
        // 共有用の保管庫は、Chrome の要求では開かない（同じパスに個人用の保管庫の登録が残っていても）。
        guard !selectedShared else { return nil }
        guard url?.standardizedFileURL == target.standardizedFileURL, let attempt = unlockWithBiometrics(reason: "Chrome のページに入力するため「\(target.lastPathComponent)」を開く", decrypting: decrypting) else { return nil }
        return Task {
            await attempt.value
            return document != nil && url?.standardizedFileURL == target.standardizedFileURL
        }
    }

    /// ブラウザの要求で開いている途中に、接続が切れたか期限が来たとき。照合と復号を取り消して閉じる。
    /// 利用者の判断ではないので、次の要求でまた自動で開けるよう、自動ロックのあとと同じ扱いにする。
    func abandonBrowserOpen() {
        lock()
        lockedAutomatically = true
    }

    /// ブラウザの要求で開けなかったとき（利用者が Touch ID を取り消した、照合に失敗したなど）。
    /// 身に覚えのない要求を繰り返させないよう、利用者が自分で開くまで、次の要求では自動で開かない。
    func declineBrowserOpen() {
        lockedAutomatically = false
    }

    /// 開いている保管庫を、この Mac で Touch ID で開けるようにするか。
    var touchIDUnlockEnabled: Bool { enrollmentState != .none }

    /// 登録には Touch ID が要る。解除は Touch ID が使えないとき（ロックアウトなど）でもできる。
    var canToggleTouchIDUnlock: Bool {
        shared == nil && document != nil && !busy && !screenLocked && !changingPassphrase && (touchIDUnlockEnabled || biometrics.available())
    }

    /// 指紋の照合中か、保管庫を復号して開いている途中。このあいだは、ロックで解錠を取り消せる。
    var canCancelUnlock: Bool { (verifyingBiometrics && document == nil) || unlocking }

    func setTouchIDUnlock(_ enabled: Bool) {
        guard canToggleTouchIDUnlock, let url else { return }
        if enabled {
            // 期限の起点は登録した時刻ではなく、パスフレーズを入力して確かめた時刻にする。
            guard let enteredAt = passphraseVerifiedAt, Enrollments.isFresh(enteredAt, now: now()) else {
                message = EnrollmentStore.staleVerification
                return
            }
            do { try enrollments.enroll(.personal(url), key, enteredAt) } catch { message = "Touch ID の登録を作れませんでした。" }
        } else {
            do { try enrollments.remove(.personal(url)) } catch { message = "Touch ID の登録を消せませんでした。" }
        }
        refreshEnrollmentState()
    }

    /// パスフレーズを入力して正しいと確かめたときに呼ぶ。期限の起点を今にする。
    /// 登録は黙って包み直さない。包み直すと、そのときこの Mac に登録されている指紋（あとから足されたものを含む）で開けるようになるからだ。
    /// 登録が期限切れか使えなかったとき、またはパスフレーズを変えたとき（changed）に限り、更新するかを利用者にたずねる。
    /// パスフレーズを変えたときに更新しなければ、古いパスフレーズを包んだ登録を消す。
    private func confirmTypedPassphrase(changed: Bool = false) {
        let time = now()
        passphraseVerifiedAt = time
        defer { refreshEnrollmentState() }
        guard let url else { return }
        let enteredAt: Date?
        do { enteredAt = try enrollments.enteredAt(.personal(url)) } catch {
            // 読めないときは更新も削除もせず、登録がないのか読めないのかを利用者が見分けられるよう知らせる。
            appendMessage("Touch ID の登録を確かめられませんでした。「ファイル」→「この Mac で Touch ID で開く」で登録を確かめてください。")
            return
        }
        guard let enteredAt else {
            pendingRenewals[url] = nil
            return
        }
        let reason: EnrollmentUpdate? = changed ? .passphraseChanged : pendingRenewals[url] ?? (Enrollments.isFresh(enteredAt, now: time) ? nil : .expired)
        guard let reason else { return }
        // ロックや自動ロックを待っているあいだは、たずねない（隠した画面から登録を変えさせない）。
        // パスフレーズを変えたときは、古いパスフレーズを包んだ登録を残さないよう、「更新しない」と同じく消す。
        guard !autoLockRequested, !screenLocked else {
            if changed { removeStaleEnrollment(url) }
            return
        }
        let generation = lockRequests
        let accepted = askEnrollmentUpdate(reason, url.lastPathComponent)
        // たずねているあいだにロックや保管庫の切り替えがあれば、登録しない。パスフレーズを変えたときは、古い登録を消す。
        guard lockRequests == generation, self.url == url, document != nil else {
            if changed { removeStaleEnrollment(url) }
            return
        }
        pendingRenewals[url] = nil
        if accepted {
            do { try enrollments.enroll(.personal(url), key, time) } catch {
                appendMessage("Touch ID の登録を更新できませんでした。")
                if changed { removeStaleEnrollment(url) }
            }
        } else if changed {
            removeStaleEnrollment(url)
        }
    }

    /// パスフレーズを変えたあと、古いパスフレーズを包んだ登録を消す。
    private func removeStaleEnrollment(_ url: URL) {
        do { try enrollments.remove(.personal(url)) } catch { appendMessage("古いパスフレーズの Touch ID の登録を消せませんでした。「ファイル」→「この Mac で Touch ID で開く」で登録を確かめてください。") }
    }

    private func appendMessage(_ text: String) {
        message = (message.map { $0 + "\n" } ?? "") + text
    }

    /// 選んでいる保管庫の、この Mac での Touch ID の登録の状態。期限は今の時刻で判定する。
    var enrollmentState: Enrollments.State {
        guard let enteredAt = enrollmentEnteredAt else { return .none }
        return Enrollments.isFresh(enteredAt, now: now()) ? .ready : .expired
    }

    /// 「自分の鍵を管理…」で鍵の登録を変えたとき。
    func refreshUnlockOptions() {
        if document == nil { detectKind() }
        refreshEnrollmentState()
    }

    /// 共有用の保管庫を選んでいるときは、保管庫のパスの登録を見ず、この Mac の鍵ごとの登録を見る。
    private func refreshEnrollmentState() {
        enrollmentEnteredAt = selectedShared ? nil : url.flatMap { (try? enrollments.enteredAt(.personal($0))) ?? nil }
        // 保管庫と同じ種類の鍵だけを候補にする。
        sharedUnlockKeys = !selectedShared ? [] : ((try? sharedKeys.keys()) ?? []).filter { key in
            key.kind == selectedKind && (try? enrollments.enteredAt(.sharedKey(key))).flatMap { $0 }.map { Enrollments.isFresh($0, now: now()) } == true
        }
    }

    private func finishBusy() {
        busy = false
        if autoLockRequested {
            autoLockRequested = false
            requestAutoLock()
        }
    }

    func canClose() -> Bool {
        guard !busy || unlocking, !screenLocked, !changingPassphrase, !creatingVault, draft == nil, !sheetOpen else { NSSound.beep(); return false }
        guard dirty else { return true }
        // 添付のプレビューのシートの上に runModal で確認を出すと、動かしたあとに操作を受け付けなくなる。先にプレビューを閉じてもらう。
        guard preview == nil else { NSSound.beep(); return false }
        let alert = NSAlert()
        alert.messageText = "未保存の変更があります"
        alert.informativeText = "変更を残すには、編集に戻って「保存」を選んでください。"
        alert.addButton(withTitle: "編集に戻る")
        alert.addButton(withTitle: "変更を破棄")
        return alert.runModal() == .alertSecondButtonReturn && !screenLocked
    }

    /// 復号して開いている途中でもロックでき、その復号の結果は捨てる。
    func lock() {
        guard !busy || unlocking else { return }
        lockRequests += 1
        dismissSheet()
        cancelBiometrics()
        clipboard.clear()
        screenLocked = false
        autoLockRequested = false
        changingPassphrase = false
        creatingVault = false
        // 秘密を含みうる編集と取り消しの履歴を消す。前にあるウインドウだけでなく、すべてのウインドウで消す。
        for window in NSApp?.windows ?? [] {
            window.makeFirstResponder(nil)
            window.undoManager?.removeAllActions()
        }
        key.resetBytes(in: 0..<key.count)
        key = Data()
        passphraseVerifiedAt = nil
        resumeKey = nil
        lockedAutomatically = false
        preview = nil
        attachmentsOnly = false
        document = nil
        shared = nil
        editing = nil
        sharedVault = nil
        pendingTrust = nil
        showingMembers = false
        creatingShared = false
        endSharedOperation()
        version = nil
        dirty = false
        selection = nil
        draft = nil
        search = ""
        shelf = .items
        message = nil
        // 開いているあいだに、鍵の種類が切り替わった保管庫が同期されていることがある。
        detectKind()
        refreshEnrollmentState()
    }

    private func fail(_ error: Error) {
        let known = (error as? VaultError)?.errorDescription ?? (error as? SharedVaultError)?.errorDescription ?? (error as? SharedKeyError)?.errorDescription ?? (error as? SharedSigningError)?.errorDescription
        message = known ?? "ファイルを処理できません。アクセス権と空き容量を確認してください。"
    }
}

/// パスフレーズを入力したあと、Touch ID の登録を更新するかたずねる理由。
enum EnrollmentUpdate: Equatable, Sendable {
    /// 前回の登録から期限が過ぎた。
    case expired
    /// 登録を使えなかった（指紋の登録が変わった、外でパスフレーズが変わったなど）。
    case unusable
    /// パスフレーズを変えた。更新しなければ登録を消す。
    case passphraseChanged

    /// アラートでたずねる。既定のボタンは「更新しない」。name は保管庫のファイル名。
    @MainActor
    static func ask(_ reason: EnrollmentUpdate, name: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Touch ID で開く登録を更新しますか？"
        let cause: String
        switch reason {
        case .expired: cause = "登録に使ったパスフレーズの入力から2週間経ったので、Touch ID では開けなくなっています。"
        case .unusable: cause = "Touch ID の登録を使えませんでした。この Mac の指紋の登録が変わった場合などに起こります。"
        case .passphraseChanged: cause = "パスフレーズを変えたので、今の登録では開けません。更新しなければ登録を消します。"
        }
        alert.informativeText = cause + "更新すると、今この Mac に登録されているすべての指紋で「\(name)」を開けるようになります。" +
            "心当たりのない指紋がないか、システム設定の「Touch ID とパスワード」で確かめてから更新してください。"
        alert.addButton(withTitle: "更新しない")
        alert.addButton(withTitle: "更新する")
        return alert.runModal() == .alertSecondButtonReturn
    }
}
