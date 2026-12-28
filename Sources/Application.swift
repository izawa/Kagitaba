import AppKit
import Combine
import SwiftUI

@MainActor
final class Application: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    let session = VaultSession(enrollments: .keychain, references: ReferenceLog(defaults: .standard), sharedTrust: .keychain,
                               sharedSigning: .secureEnclave(root: SharedKeyStore().root),
                               reveal: { NSWorkspace.shared.activateFileViewerSelecting([$0]) })
    var window: NSWindow!
    private var pending: URL?
    /// Kagitaba を操作しないまま、この時間が過ぎたら自動ロックする。
    static let autoLockAfter: Duration = .seconds(5 * 60)
    private var lastActivity = ContinuousClock.now
    private var seenClipboardChange = 0
    private var idleTimer: Timer?
    /// Touch ID の照合が始まったときと終わったときに、自動ロックの期限を数え直す。
    private var biometricWatch: AnyCancellable?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    /// Chrome 拡張機能との連携を入れているか。既定は切る。
    static let browserLinkKey = "ChromeExtensionLinkEnabled"
    /// Chrome の要求で、本体の起動直後に Touch ID で開く保管庫のパス。空なら自動では開かない（中継役も本体を起動しない）。
    static let autoOpenKey = "ChromeAutoOpenVault"
    /// 起動したときに選ぶ保管庫のパス。空なら選ばない。
    static let defaultVaultKey = "DefaultVault"
    /// 中継役が本体を裏で起動するときに付ける引数。ウインドウを前に出さないためだけに使い、守りの判断には使わない。
    static let backgroundArgument = "-KagitabaBackground"
    private let launchedInBackground = CommandLine.arguments.contains(backgroundArgument)
    /// メインのウインドウを出したことがあるか。出す前に承認のパネルを閉じても、最後のウインドウを閉じたとして終了しないようにする。
    private var windowShown = false
    private lazy var approval = BrowserApproval(session: session, present: ApprovalPanel.present,
                                                presentOpening: OpeningPanel.present,
                                                checkIdle: { [weak self] in _ = self?.lockIfIdle() },
                                                bringForward: { [weak self] in self?.showWindow() },
                                                autoOpenTarget: {
                                                    UserDefaults.standard.string(forKey: Self.autoOpenKey).flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
                                                },
                                                frontmostBrowser: {
                                                    NSWorkspace.shared.frontmostApplication.flatMap { $0.bundleIdentifier == "com.google.Chrome" ? $0 : nil }
                                                })
    private lazy var browserLink = BrowserLink(approval: approval)
    private let updater = UpdateController()
    /// 「アップデートを確認…」のウインドウ。メインのウインドウとは別で、閉じても保管庫はロックしない。
    private var updateWindow: NSWindow?
    /// 「利用マニュアル…」のウインドウ。閉じても保管庫はロックしない。
    private var guideWindow: NSWindow?
    private var sharedKeysWindow: NSWindow?
    private var sharedKeys: SharedKeysModel?
    /// 自動ロックの要求と、保管庫のロック（どの経路でも）を受けて、「自分の鍵を管理…」で入力中のパスフレーズを捨てる。
    private var lockWatch: AnyCancellable?
    /// 「自分の鍵を管理…」で Touch ID の登録を変えたとき、解錠の欄の「Touch ID で開く」を出し直す。
    private var enrollmentWatch: AnyCancellable?
    /// 共有用の保管庫を開いているあいだ、ウインドウのサブタイトルに共有の種類と世代を出す。
    private var sharedWatch: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: [
            "NSQuitAlwaysKeepsWindows": false,
            Self.browserLinkKey: false
        ])
        // パスワードや鍵の値を書き換えないよう、自動の修正と置換を切る。既定値として登録するだけでは、
        // システム設定で「スマート引用符とスマートダッシュを使用」を入れた利用者の設定が優先されるので、アプリの設定に書く。
        for key in ["NSAutomaticSpellingCorrectionEnabled", "NSAutomaticQuoteSubstitutionEnabled",
                    "NSAutomaticDashSubstitutionEnabled", "NSAutomaticTextReplacementEnabled"] {
            UserDefaults.standard.set(false, forKey: key)
        }
        let menu = NSMenu()
        let app = submenu("Kagitaba", in: menu)
        command("Kagitaba について", #selector(showAbout), "", in: app)
        command("アップデートを確認…", #selector(checkForUpdates), "", in: app)
        app.addItem(.separator())
        command("Chrome 拡張機能と連携する", #selector(toggleBrowserLink), "", in: app)
        command("Chrome ウェブストアから拡張機能をインストールする", #selector(openExtensionStore), "", in: app)
        command("同梱の拡張機能を表示（開発用）…", #selector(revealBrowserExtension), "", in: app)
        app.addItem(.separator())
        command("この Mac の参照履歴を消去…", #selector(clearReferences), "", in: app)
        app.addItem(.separator())
        app.addItem(withTitle: "Kagitaba を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = submenu("ファイル", in: menu)
        command("保管庫を開く…", #selector(choose), "o", in: file)
        command("空の保管庫を作る…", #selector(createVault), "", in: file)
        let shared = NSMenuItem(title: "共有保管庫", action: nil, keyEquivalent: "")
        shared.submenu = NSMenu(title: "共有保管庫")
        file.addItem(shared)
        command("自分の鍵を管理…", #selector(showSharedKeys), "", in: shared.submenu!)
        command("メンバーを確認…", #selector(showMembers), "", in: shared.submenu!)
        command("メンバーを変更…", #selector(changeMembers), "", in: shared.submenu!)
        command("個人用の保管庫から取り込む…", #selector(importFromPersonal), "", in: shared.submenu!)
        command("バックアップから項目を取り込む…", #selector(importFromBackup), "", in: shared.submenu!)
        command("共有保管庫を作る…", #selector(createSharedVault), "", in: shared.submenu!)
        command("作業控えを書き出す…", #selector(saveWorkingCopy), "", in: shared.submenu!)
        // 「項目を追加」は種類を選ぶ下位メニュー。⌘N はログイン。
        let add = NSMenuItem(title: "項目を追加", action: nil, keyEquivalent: "")
        add.submenu = NSMenu(title: "項目を追加")
        for template in ItemTemplate.allCases {
            let item = NSMenuItem(title: template.name, action: #selector(addItem(_:)), keyEquivalent: template == .login ? "n" : "")
            item.target = self
            item.representedObject = template.rawValue
            add.submenu?.addItem(item)
        }
        file.addItem(add)
        file.addItem(.separator())
        command("保存", #selector(save), "s", in: file)
        command("別名で保存…", #selector(saveCopy), "S", in: file)
        file.addItem(.separator())
        command("パスフレーズを変更…", #selector(changePassphrase), "", in: file)
        command("この Mac で Touch ID で開く", #selector(toggleTouchIDUnlock), "", in: file)
        command("起動したらこの保管庫を選ぶ", #selector(toggleDefaultVault), "", in: file)
        command("Chrome から呼ばれたら Touch ID でこの保管庫を開く", #selector(toggleAutoOpen), "", in: file)
        command("保管庫をロック", #selector(lock), "l", in: file)
        let edit = submenu("編集", in: menu)
        for (name, selector, key) in [("取り消す", "undo:", "z"), ("やり直す", "redo:", "Z")] {
            edit.addItem(withTitle: name, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        // コピーとカットは、書き込んだ内容を自動消去の対象にするため Application を経由する。
        command("カット", #selector(cutSelection(_:)), "x", in: edit)
        command("コピー", #selector(copySelection(_:)), "c", in: edit)
        for (name, selector, key) in [("ペースト", "paste:", "v"), ("すべて選択", "selectAll:", "a")] {
            edit.addItem(withTitle: name, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        let help = submenu("ヘルプ", in: menu)
        command("利用マニュアル…", #selector(showAssistantGuide), "", in: help)
        NSApp.helpMenu = help
        NSApp.mainMenu = menu
        let view = NSHostingView(rootView: VaultView(session: session))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 630),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Kagitaba"
        sharedWatch = session.$shared.sink { [weak self] shared in
            self?.window?.subtitle = shared.map { "共有・\($0.editable ? "編集可能" : "閲覧のみ")・第\($0.generation)世代" } ?? ""
        }
        window.contentView = view
        window.minSize = NSSize(width: 690, height: 445)
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        // 中継役が裏で起動したときは、Chrome から前面を奪わない。Dock から開き直したらウインドウを出す。
        if !launchedInBackground {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            windowShown = true
        }
        if let pending {
            session.selectFile(pending)
            self.pending = nil
            if launchedInBackground { showWindow() }   // 起動の途中で Finder から開いた保管庫は、ウインドウを出して見せる
        } else if !launchedInBackground, let path = UserDefaults.standard.string(forKey: Self.defaultVaultKey), !path.isEmpty {
            // 中継役が裏で起動したときは選ばず、Chrome から呼ばれたときの自動で開く処理に任せる。
            session.selectDefault(URL(fileURLWithPath: path))
        }
        startAutoLock()
        updater.removeLeftovers()
        if UserDefaults.standard.bool(forKey: Self.browserLinkKey) { setBrowserLink(true) }
    }

    /// 連携を入れると、待ち受けを始めてからホストの登録ファイルを書く。切ると、登録ファイルを消してから待ち受けをやめ、承認を失効させる。
    /// 登録ファイルを書くのも消すのも、待ち受けのロックを持っているあいだだけにし、ほかの Kagitaba の登録に触れない。
    private func setBrowserLink(_ enabled: Bool) {
        guard enabled else {
            if browserLink.running {
                ChromeHostRegistration.remove()
                UserDefaults.standard.set(false, forKey: Self.browserLinkKey)
            }
            browserLink.stop()
            return
        }
        do {
            try browserLink.start()
            do {
                try ChromeHostRegistration.write()
            } catch {
                browserLink.stop()
                throw error
            }
            UserDefaults.standard.set(true, forKey: Self.browserLinkKey)
        } catch {
            if launchedInBackground && !window.isVisible { return }   // 裏で起動したときは、ウインドウのない警告を出さない
            let alert = NSAlert()
            alert.messageText = "Chrome 拡張機能と連携できません"
            alert.informativeText = (error as? LocalizedError)?.errorDescription ?? "ホストの登録ファイルを書けませんでした。"
            alert.runModal()
        }
    }

    @objc func toggleBrowserLink() { setBrowserLink(!browserLink.running) }

    /// Chrome ウェブストアの拡張機能のページを、Google Chrome で開く。中継役は Chrome から起動されたときだけ動くので、
    /// 既定のブラウザがほかのもの（Safari、Edge など）でも Chrome で開く。
    @objc func openExtensionStore() {
        guard let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") else {
            let alert = NSAlert()
            alert.messageText = "Google Chrome が見つかりません"
            alert.informativeText = "Kagitaba の拡張機能は Google Chrome で使います。Chrome を入れてから、もう一度選んでください。"
            alert.runModal()
            return
        }
        NSWorkspace.shared.open([BrowserExtension.storeURL], withApplicationAt: chrome, configuration: NSWorkspace.OpenConfiguration())
    }

    /// 手元から読み込む拡張機能のフォルダ（アプリに同梱したもの）の場所と読み込み方を示す。開発や確認のための入れ方。
    /// Chrome のファイルを選ぶ画面は .app の中に入れないので、パスを貼り付けて選ぶ方法を案内する。
    /// 一覧を参照日で並べるための、この Mac の記録を消す。保管庫は変えない。
    @objc func clearReferences() {
        let alert = NSAlert()
        alert.messageText = "この Mac の参照履歴を消去しますか？"
        alert.informativeText = "項目を最後に参照した日時の記録を、すべての保管庫について消します。保管庫の中身は変わりません。消した記録は元に戻せません。"
        alert.addButton(withTitle: "消去")
        alert.addButton(withTitle: "キャンセル")
        if alert.runModal() == .alertFirstButtonReturn { session.clearReferences() }
    }

    @objc func revealBrowserExtension() {
        let folder = Bundle.main.resourceURL!.appendingPathComponent("BrowserExtension", isDirectory: true)
        let alert = NSAlert()
        alert.messageText = "同梱の拡張機能"
        alert.informativeText = "Chrome の chrome://extensions で「デベロッパー モード」を入れ、「パッケージ化されていない拡張機能を読み込む」で次のフォルダを選んでください。"
            + "ファイルを選ぶ画面で ⌘⇧G を押してパスを貼り付けると、アプリの中のフォルダも選べます。\n\n" + folder.path
        alert.addButton(withTitle: "パスをコピー")
        alert.addButton(withTitle: "Finder で開く")
        alert.addButton(withTitle: "閉じる")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(folder.path, forType: .string)
        case .alertSecondButtonReturn:
            NSWorkspace.shared.open(folder)
        default:
            break
        }
    }

    private func startAutoLock() {
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
            guard let self else { return event }
            // 期限を過ぎてからの最初の操作は、ロックしたうえで捨てる。解除欄への Return などを届けない。
            if self.lockIfIdle() { return nil }
            self.lastActivity = .now
            return event
        }
        // 右クリックのメニューなどで標準のコピー・カットを選んだ場合は、その動作の前後でクリップボードの変化を確かめる。
        let center = NotificationCenter.default
        func isCopyOrCut(_ note: Notification) -> Bool {
            guard let action = (note.userInfo?["MenuItem"] as? NSMenuItem)?.action else { return false }
            return [NSSelectorFromString("copy:"), NSSelectorFromString("cut:")].contains(action)
        }
        observers.append((center, center.addObserver(forName: NSMenu.willSendActionNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { if let self, isCopyOrCut(note) { self.seenClipboardChange = self.session.clipboardChangeCount } }
        }))
        observers.append((center, center.addObserver(forName: NSMenu.didSendActionNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { if isCopyOrCut(note) { self?.adoptClipboardChange() } }
        }))
        // 指紋の照合は Kagitaba のイベントに現れない。数え直さないと、照合や復号の途中、開いた直後に期限が来て、開いた保管庫を閉じてしまう。
        // 照合は保管庫を閉じているか画面を隠しているあいだにしか始まらないので、開いている保管庫の期限は、ブラウザの要求では延びない。
        // 「自分の鍵を管理…」でパスフレーズを入力しているあいだは数え直さず、入力を捨てる時刻を要求で遅らせない。
        biometricWatch = session.$verifyingBiometrics.removeDuplicates().dropFirst().sink { [weak self] _ in
            guard let self, self.sharedKeysWindow?.attachedSheet == nil else { return }
            self.lastActivity = .now
        }
        // アラートやファイルパネルの表示中も判定するよう、共通のランループモードに登録する。
        let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.lockIfIdle() }
        }
        RunLoop.main.add(timer, forMode: .common)
        idleTimer = timer
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        // スリープ、画面のスリープ、ユーザーの切り替え、画面ロックでロックする。
        let triggers: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.willSleepNotification), (workspace, NSWorkspace.screensDidSleepNotification),
            (workspace, NSWorkspace.sessionDidResignActiveNotification), (distributed, Notification.Name("com.apple.screenIsLocked"))
        ]
        for (center, name) in triggers {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.session.requestAutoLock() }
            }
            observers.append((center, token))
        }
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        guard let url = urls.first, url.isFileURL else { return }
        if window == nil { pending = url } else {
            session.selectFile(url)
            // 裏で起動してウインドウを出していなくても、Finder から開いたときは出す。
            showWindow()
        }
    }

    private func submenu(_ title: String, in menu: NSMenu) -> NSMenu {
        let parent = NSMenuItem()
        menu.addItem(parent)
        let sub = NSMenu(title: title)
        parent.submenu = sub
        return sub
    }

    private func command(_ name: String, _ selector: Selector, _ shortcut: String, in menu: NSMenu) {
        menu.addItem(withTitle: name, action: selector, keyEquivalent: shortcut).target = self
    }

    @discardableResult
    private func lockIfIdle() -> Bool {
        guard ContinuousClock.now - lastActivity >= Self.autoLockAfter else { return false }
        lastActivity = .now
        session.requestAutoLock()
        return true
    }

    /// 標準のコピー・カットの前後でクリップボードが変わっていれば、その内容を消去の対象にする。
    private func adoptClipboardChange() {
        let change = session.clipboardChangeCount
        guard change != seenClipboardChange else { return }
        seenClipboardChange = change
        session.adoptClipboard()
    }

    /// 「編集」メニューの ⌘C・⌘X。標準の copy:・cut: を送り、KagitabaApplication.sendAction を通す。
    @objc func copySelection(_ sender: Any?) { copyOrCut(cut: false, sender) }
    @objc func cutSelection(_ sender: Any?) { copyOrCut(cut: true, sender) }

    private func copyOrCut(cut: Bool, _ sender: Any?) {
        let before = session.clipboardChangeCount
        NSApp.sendAction(NSSelectorFromString(cut ? "cut:" : "copy:"), to: nil, from: sender)
        if session.clipboardChangeCount != before { adoptClipboardChange() }
    }

    /// 標準のコピー・カット（右クリックのメニュー、「編集」メニュー、⌘C・⌘X）を、最初の書き込みから秘密として扱う。
    /// 保管庫を開いているあいだ、受け手が文字列を選んだ NSTextView なら、コピーボタンと同じ方法（ほかの端末に渡さず、
    /// 秘匿の型を付ける）で書き込み、true を返す。受け手が NSTextView でなければ（項目のタイトルなど秘密ではない文）
    /// false を返して標準の処理に任せる（書き込まれたあとで adoptClipboardChange が消去の対象にする）。
    /// パスワード欄（NSSecureTextField）は macOS の既定どおりコピーしない。読み取り専用の欄ではカットしない。
    func secureCopy(cut: Bool, to target: Any?, from sender: Any?) -> Bool {
        guard session.document != nil else { return false }
        let action = NSSelectorFromString(cut ? "cut:" : "copy:")
        guard let text = (target ?? NSApp.target(forAction: action, to: nil, from: sender)) as? NSTextView,
              !(text.delegate is NSSecureTextField) else { return false }
        guard !session.screenLocked, !cut || text.isEditable else { return true }   // 画面を隠しているあいだと、読み取り専用の欄のカットは何もしない
        let selected = text.selectedRanges.map { (text.string as NSString).substring(with: $0.rangeValue) }.joined()
        guard !selected.isEmpty, session.copy(selected) else { return true }
        seenClipboardChange = session.clipboardChangeCount
        if cut { text.delete(sender) }
        return true
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if [#selector(showAbout), #selector(checkForUpdates), #selector(showAssistantGuide), #selector(showSharedKeys)].contains(item.action) { return true }   // 保管庫の秘密を表示しないので、いつでも開ける
        // この3つは runModal で警告を出すことがあるので、添付のパネルや確認のシートを出しているあいだは選べない。
        if [#selector(openExtensionStore), #selector(revealBrowserExtension)].contains(item.action) { return !session.sheetOpen }
        if item.action == #selector(toggleBrowserLink) {
            item.state = browserLink.running ? .on : .off
            return !session.sheetOpen
        }
        if [#selector(changeMembers), #selector(importFromBackup), #selector(importFromPersonal)].contains(item.action) { return session.canChangeShared }
        if item.action == #selector(createSharedVault) { return session.canCreateShared }
        if item.action == #selector(saveWorkingCopy) { return session.canSaveWorkingCopy }
        if item.action == #selector(showMembers) { return session.shared != nil && !session.screenLocked && !session.sheetOpen }
        if item.action == #selector(lock), session.canCancelUnlock { return true }   // 照合中・復号中の解錠を取り消す
        if item.action == #selector(toggleAutoOpen) {
            let selected = autoOpenSelected
            item.state = selected ? .on : .off
            guard session.shared == nil else { return false }
            // 設定するには、Touch ID の登録がある保管庫を開いている必要がある。保管庫を開いていなければ、設定があるときに解除できる。
            let configured = UserDefaults.standard.string(forKey: Self.autoOpenKey).map { !$0.isEmpty } ?? false
            if session.document == nil { return configured }
            return selected || (session.touchIDUnlockEnabled && !session.screenLocked)
        }
        if item.action == #selector(toggleDefaultVault) {
            // 設定するには、保管庫を開いている必要がある（パスフレーズが通ったファイルだけを登録する）。保管庫を開いていなければ、
            // 設定があるときに解除だけができる。そのときは、選ぶと解除になることが分かるよう、チェックを付けて見せる。
            let configured = UserDefaults.standard.string(forKey: Self.defaultVaultKey).map { !$0.isEmpty } ?? false
            if session.document == nil {
                item.state = configured ? .on : .off
                return configured
            }
            item.state = defaultVaultSelected ? .on : .off
            return !session.screenLocked
        }
        if item.action == #selector(toggleTouchIDUnlock) {
            item.state = session.touchIDUnlockEnabled ? .on : .off
            return session.canToggleTouchIDUnlock && session.preview == nil && session.draft == nil && !session.sheetOpen
        }
        if item.action == #selector(copySelection(_:)) || item.action == #selector(cutSelection(_:)) {
            let cut = item.action == #selector(cutSelection(_:))
            let target = NSApp.target(forAction: NSSelectorFromString(cut ? "cut:" : "copy:"), to: nil, from: item)
            // 読み取り専用の欄（添付のプレビューなど）では、カットを選べない。
            if cut, session.document != nil, let text = target as? NSTextView, !text.isEditable { return false }
            return !session.screenLocked && target != nil
        }
        if session.screenLocked { return false }
        guard !session.busy, !session.changingPassphrase, !session.creatingVault, session.draft == nil, !session.sheetOpen else { return false }
        if session.preview != nil { return item.action == #selector(lock) }
        switch item.action {
        case #selector(changePassphrase): return session.canChangePassphrase
        case #selector(choose): return !session.verifyingBiometrics
        case #selector(clearReferences): return true
        case #selector(createVault): return session.canCreateVault
        case #selector(addItem(_:)): return session.document != nil && session.canModify
        case #selector(saveCopy): return session.document != nil && session.isPersonal
        case #selector(save): return session.canModify && session.dirty
        default: return session.document != nil
        }
    }

    @objc func changePassphrase() { session.beginPassphraseChange() }

    @objc func toggleTouchIDUnlock() { session.setTouchIDUnlock(!session.touchIDUnlockEnabled) }

    /// 開いている保管庫を、Chrome から呼ばれたときに自動で開く保管庫にするか。
    /// 設定した保管庫を選んでいるときか、保管庫を開いていないとき（設定した保管庫を移動・削除したときなど）は、解除する。
    @objc func toggleAutoOpen() {
        guard session.shared == nil else { return }
        if autoOpenSelected || session.document == nil {
            UserDefaults.standard.removeObject(forKey: Self.autoOpenKey)
            approval.cancelPending()   // 自動で開いている途中なら取り消す
        } else if let url = session.url, session.touchIDUnlockEnabled {
            UserDefaults.standard.set(url.standardizedFileURL.path, forKey: Self.autoOpenKey)
        }
    }

    /// 開いている保管庫を、起動したときに選ぶ保管庫にするか。設定した保管庫を開いているときか、
    /// 保管庫を開いていないとき（設定した保管庫を移動・削除したときなど）は、解除する。
    @objc func toggleDefaultVault() {
        if defaultVaultSelected || session.document == nil {
            UserDefaults.standard.removeObject(forKey: Self.defaultVaultKey)
        } else if let url = session.url {
            UserDefaults.standard.set(url.standardizedFileURL.path, forKey: Self.defaultVaultKey)
        }
    }

    /// 開いている保管庫が、起動したときに選ぶ保管庫として設定されているか。
    private var defaultVaultSelected: Bool {
        guard let path = UserDefaults.standard.string(forKey: Self.defaultVaultKey), !path.isEmpty else { return false }
        return session.url?.standardizedFileURL.path == path
    }

    /// 開いている保管庫が、自動で開く保管庫として設定されているか。
    private var autoOpenSelected: Bool {
        guard let path = UserDefaults.standard.string(forKey: Self.autoOpenKey), !path.isEmpty else { return false }
        return session.url?.standardizedFileURL.path == path
    }

    /// メインのウインドウを前に出す。
    private func showWindow() {
        windowShown = true
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    /// Dock のアイコンを押したとき。裏で起動してウインドウを出していなければ出す。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // 承認の画面だけが見えていても、メインのウインドウが見えていなければ出す。
        if !window.isVisible { showWindow() }
        return true
    }

    /// 標準の「について」のパネルを開く。版の横に、ビルド番号とビルドしたコミットを出す。
    @objc func showAbout() {
        let info = Bundle.main.infoDictionary ?? [:]
        let build = info["CFBundleVersion"] as? String ?? "?"
        let commit = info["KagitabaCommit"] as? String ?? "?"
        NSApp.orderFrontStandardAboutPanel(options: [.version: "\(build), \(commit)"])
        NSApp.activate(ignoringOtherApps: true)
    }
    /// 「利用マニュアル…」。AI アシスタントへの頼み方の文面を出す。秘密を扱わないので、ロック中でも開ける。
    @objc func showAssistantGuide() {
        if guideWindow == nil {
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "利用マニュアル"
            window.isRestorable = false
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: AssistantGuideView())
            window.center()
            guideWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        guideWindow?.makeKeyAndOrderFront(nil)
    }
    /// 「メンバーを確認…」。開いている共有用の保管庫の名簿を出す。
    @objc func showMembers() { session.showingMembers = true }
    /// 「メンバーを変更…」。未保存の編集があるときは使えない。
    @objc func changeMembers() { session.beginSharedOperation(.members) }
    /// 「バックアップから項目を取り込む…」。未保存の編集があるときは使えない。
    @objc func importFromBackup() { session.beginSharedOperation(.backups) }
    /// 「個人用の保管庫から取り込む…」。未保存の編集があるときは使えない。
    @objc func importFromPersonal() { session.beginSharedOperation(.personal) }
    /// 「共有保管庫を作る…」。鍵と名前を選ぶシートを出す。
    @objc func createSharedVault() { session.beginCreateShared() }
    /// 「作業控えを書き出す…」。保存できなかった共有保管庫の編集を、この Mac に残す。
    @objc func saveWorkingCopy() { session.saveWorkingCopy() }
    /// 「自分の鍵を管理…」。共有保管庫を開く鍵を扱う。保管庫を開いていなくても使える。
    @objc func showSharedKeys() {
        if sharedKeysWindow == nil {
            let store = SharedKeyStore()
            let model = SharedKeysModel(store: store, signing: .secureEnclave(root: store.root), enrollments: .keychain)
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "自分の鍵を管理"
            window.isRestorable = false
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: SharedKeysView(model: model))
            window.center()
            model.window = window
            sharedKeysWindow = window
            sharedKeys = model
            lockWatch = session.$lockRequests.dropFirst().map { _ in () }
                .merge(with: session.$document.dropFirst().filter { $0 == nil }.map { _ in () })
                .sink { [weak model] in model?.cancelInput() }
            enrollmentWatch = model.$enrollmentStatus.dropFirst().sink { [weak session] _ in session?.refreshUnlockOptions() }
        }
        sharedKeys?.refresh()
        NSApp.activate(ignoringOtherApps: true)
        sharedKeysWindow?.makeKeyAndOrderFront(nil)
    }
    /// 「アップデートを確認…」。選ぶたびに GitHub に一度問い合わせる（進行中なら何もしない）。秘密を扱わないので、ロック中でも開ける。
    @objc func checkForUpdates() {
        if updateWindow == nil {
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "アップデートを確認"
            window.isRestorable = false
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: UpdateView(updater: updater) { [weak window] in window?.close() })
            window.center()
            updateWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        updateWindow?.makeKeyAndOrderFront(nil)
        updater.check()
    }
    @objc func choose() { session.choose() }
    @objc func createVault() { session.beginCreateVault() }
    @objc func save() { session.save(asCopy: false) }
    @objc func saveCopy() { session.save(asCopy: true) }
    @objc func addItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let template = ItemTemplate(rawValue: raw) else { return }
        session.startEdit(new: template)
    }
    @objc func lock() { if session.canClose() { session.lock() } }
    func windowShouldClose(_ sender: NSWindow) -> Bool { session.canClose() }
    func windowWillClose(_ notification: Notification) { session.lock() }
    func applicationWillTerminate(_ notification: Notification) {
        // 登録ファイルは残し、本体が動いていないことをホストが app_unavailable で伝えられるようにする。
        browserLink.stop()
        session.lock()
        updater.finishAtQuit()
    }
    /// メインのウインドウを閉じたら終了する。裏で起動してメインのウインドウを出していないあいだは、承認のパネルを閉じても終了しない。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { windowShown }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // 入れ替えは、未保存の変更などの確認を通って終了が決まってから行う。入れ替えられなければ終了を取りやめる。
        guard session.canClose() else { return .terminateCancel }
        return updater.swapForInstall() ? .terminateNow : .terminateCancel
    }
    func applicationShouldSaveApplicationState(_ sender: NSApplication) -> Bool { false }
    func applicationShouldRestoreApplicationState(_ sender: NSApplication) -> Bool { false }
}

@main struct Kagitaba {
    @MainActor static func main() {
        let app = KagitabaApplication.shared as! KagitabaApplication
        let delegate = Application()
        app.secureCopy = { [unowned delegate] in delegate.secureCopy(cut: $0, to: $1, from: $2) }
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

/// 送られる copy:・cut: を、送り先に届く前に Application に渡すアプリ。
/// 右クリックのメニューの「コピー」も NSApp.sendAction を通るので、標準の処理が平文をクリップボードに書く前に秘密として扱える。
final class KagitabaApplication: NSApplication {
    /// copy:・cut: を受け取って処理したら true を返す。引数は、カットかどうか、送り先、送り元。
    var secureCopy: ((Bool, Any?, Any?) -> Bool)?

    override func sendAction(_ action: Selector, to target: Any?, from sender: Any?) -> Bool {
        let copy = NSSelectorFromString("copy:"), cut = NSSelectorFromString("cut:")
        if action == copy || action == cut, let secureCopy, secureCopy(action == cut, target, sender) { return true }
        return super.sendAction(action, to: target, from: sender)
    }
}
