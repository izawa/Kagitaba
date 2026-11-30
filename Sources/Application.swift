import AppKit
import SwiftUI

@MainActor
final class Application: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    let session = VaultSession(enrollments: .keychain)
    var window: NSWindow!
    private var pending: URL?
    /// Kagitaba を操作しないまま、この時間が過ぎたら自動ロックする。
    static let autoLockAfter: Duration = .seconds(5 * 60)
    private var lastActivity = ContinuousClock.now
    private var seenClipboardChange = 0
    private var idleTimer: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    /// Chrome 拡張機能との連携を入れているか。既定は切る。
    static let browserLinkKey = "ChromeExtensionLinkEnabled"
    private lazy var approval = BrowserApproval(session: session, present: ApprovalPanel.present,
                                                checkIdle: { [weak self] in _ = self?.lockIfIdle() })
    private lazy var browserLink = BrowserLink(approval: approval)

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: [
            "NSQuitAlwaysKeepsWindows": false,
            "NSAutomaticSpellingCorrectionEnabled": false,
            "NSAutomaticQuoteSubstitutionEnabled": false,
            "NSAutomaticDashSubstitutionEnabled": false,
            Self.browserLinkKey: false
        ])
        let menu = NSMenu()
        let app = submenu("Kagitaba", in: menu)
        command("Kagitaba について", #selector(showAbout), "", in: app)
        app.addItem(.separator())
        command("Chrome 拡張機能と連携する", #selector(toggleBrowserLink), "", in: app)
        command("Chrome 拡張機能のフォルダを表示", #selector(revealBrowserExtension), "", in: app)
        app.addItem(.separator())
        app.addItem(withTitle: "Kagitaba を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = submenu("ファイル", in: menu)
        command("保管庫を開く…", #selector(choose), "o", in: file)
        command("空の保管庫を作る…", #selector(createVault), "", in: file)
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
        NSApp.mainMenu = menu
        let view = NSHostingView(rootView: VaultView(session: session))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 630),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Kagitaba"
        window.contentView = view
        window.minSize = NSSize(width: 690, height: 445)
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let pending { session.selectFile(pending); self.pending = nil }
        startAutoLock()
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
            let alert = NSAlert()
            alert.messageText = "Chrome 拡張機能と連携できません"
            alert.informativeText = (error as? LocalizedError)?.errorDescription ?? "ホストの登録ファイルを書けませんでした。"
            alert.runModal()
        }
    }

    @objc func toggleBrowserLink() { setBrowserLink(!browserLink.running) }

    /// 手元から読み込む拡張機能のフォルダ（アプリに同梱したもの）の場所と読み込み方を示す。
    /// Chrome のファイルを選ぶ画面は .app の中に入れないので、パスを貼り付けて選ぶ方法を案内する。
    @objc func revealBrowserExtension() {
        let folder = Bundle.main.resourceURL!.appendingPathComponent("BrowserExtension", isDirectory: true)
        let alert = NSAlert()
        alert.messageText = "Chrome 拡張機能のフォルダ"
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
        if window == nil { pending = url } else { session.selectFile(url) }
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

    /// ⌘C・⌘X は、選択した文字列をコピーボタンと同じ方法（ほかの端末に渡さず、秘匿の型を付ける）で書き込む。
    @objc func copySelection(_ sender: Any?) { copyOrCut(cut: false, sender) }
    @objc func cutSelection(_ sender: Any?) { copyOrCut(cut: true, sender) }

    private func copyOrCut(cut: Bool, _ sender: Any?) {
        // パスワード欄（NSSecureTextField）からのコピーは、macOS の既定どおり行わない。
        if session.document != nil, let text = NSApp.keyWindow?.firstResponder as? NSTextView, !(text.delegate is NSSecureTextField) {
            let selected = text.selectedRanges.map { (text.string as NSString).substring(with: $0.rangeValue) }.joined()
            guard !selected.isEmpty, session.copy(selected) else { return }
            seenClipboardChange = session.clipboardChangeCount
            if cut { text.delete(sender) }
        } else {
            let before = session.clipboardChangeCount
            NSApp.sendAction(NSSelectorFromString(cut ? "cut:" : "copy:"), to: nil, from: sender)
            if session.clipboardChangeCount != before { adoptClipboardChange() }
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(showAbout) || item.action == #selector(revealBrowserExtension) { return true }   // 秘密を表示しないので、いつでも開ける
        if item.action == #selector(toggleBrowserLink) {
            item.state = browserLink.running ? .on : .off
            return true
        }
        if item.action == #selector(lock), session.canCancelUnlock { return true }   // 照合中・復号中の解錠を取り消す
        if item.action == #selector(toggleTouchIDUnlock) {
            item.state = session.touchIDUnlockEnabled ? .on : .off
            return session.canToggleTouchIDUnlock && session.preview == nil && session.draft == nil
        }
        if item.action == #selector(copySelection(_:)) || item.action == #selector(cutSelection(_:)) {
            let standard = NSSelectorFromString(item.action == #selector(copySelection(_:)) ? "copy:" : "cut:")
            return !session.screenLocked && NSApp.target(forAction: standard, to: nil, from: item) != nil
        }
        if session.screenLocked { return false }
        guard !session.busy, !session.changingPassphrase, !session.creatingVault, session.draft == nil else { return false }
        if session.preview != nil { return item.action == #selector(lock) }
        switch item.action {
        case #selector(changePassphrase): return session.canChangePassphrase
        case #selector(choose): return true
        case #selector(createVault): return session.canCreateVault
        case #selector(save): return session.dirty
        default: return session.document != nil
        }
    }

    @objc func changePassphrase() { session.beginPassphraseChange() }

    @objc func toggleTouchIDUnlock() { session.setTouchIDUnlock(!session.touchIDUnlockEnabled) }

    /// 標準の「について」のパネルを開く。版の横に、ビルド番号とビルドしたコミットを出す。
    @objc func showAbout() {
        let info = Bundle.main.infoDictionary ?? [:]
        let build = info["CFBundleVersion"] as? String ?? "?"
        let commit = info["KagitabaCommit"] as? String ?? "?"
        NSApp.orderFrontStandardAboutPanel(options: [.version: "\(build), \(commit)"])
        NSApp.activate(ignoringOtherApps: true)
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
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        session.canClose() ? .terminateNow : .terminateCancel
    }
    func applicationShouldSaveApplicationState(_ sender: NSApplication) -> Bool { false }
    func applicationShouldRestoreApplicationState(_ sender: NSApplication) -> Bool { false }
}

@main struct Kagitaba {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = Application()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
