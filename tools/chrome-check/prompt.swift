// Chrome での確認に使う、使い捨ての承認役のアプリ。確認用のホストの知らせを受けて承認の画面を出す。
// 起動の引数で出し方を選ぶ。activate：アプリを前に出して普通のウインドウを出す。panel：アプリを前に出さないパネルを出す。
import AppKit

@main
struct PromptApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = PromptDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

final class PromptDelegate: NSObject, NSApplicationDelegate {
    let panelMode = CommandLine.arguments.contains("panel")
    let center = DistributedNotificationCenter.default()
    var window: NSWindow?
    var request = ""
    var previous: NSRunningApplication?
    var measured: [String: Any] = [:]
    var shownAt = Date()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // ⌘Q で終了できるよう、終了だけのメニューを置く。
        let menu = NSMenu()
        let appItem = NSMenuItem()
        appItem.submenu = NSMenu()
        appItem.submenu?.addItem(withTitle: "ChromeCheckPrompt を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(appItem)
        NSApp.mainMenu = menu
        center.addObserver(forName: .init("org.izawa.spike.chromecheck.prompt"), object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.show(note.object as? String ?? "") }
        }
        // 画面を出してから、アプリが前面になるまでの時間を記録する。
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.window != nil, self.measured["activeAfterMs"] == nil else { return }
                self.measured["activeAfterMs"] = Int(Date().timeIntervalSince(self.shownAt) * 1000)
            }
        }
        center.addObserver(forName: .init("org.izawa.spike.chromecheck.cancel"), object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, self.window != nil, self.request == note.object as? String else { return }
                self.finish("timeout")
            }
        }
        let status = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 90), styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
        status.title = "承認役（\(panelMode ? "パネル方式" : "前に出す方式")）"
        status.contentView = label("待っています。Chrome で確認用の拡張機能のボタンを押してください。", frame: NSRect(x: 16, y: 20, width: 388, height: 50))
        status.center()
        status.orderFront(nil)
    }

    func label(_ text: String, frame: NSRect) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.frame = frame
        return field
    }

    func show(_ id: String) {
        guard window == nil else {
            center.postNotificationName(.init("org.izawa.spike.chromecheck.busy"), object: id, userInfo: nil, deliverImmediately: true)
            return
        }
        request = id
        previous = NSWorkspace.shared.frontmostApplication
        measured = ["measured": false, "frontmostBefore": previous?.bundleIdentifier ?? "",
                    "frontmostBeforePID": Int(previous?.processIdentifier ?? 0), "activeAtShow": NSApp.isActive]
        shownAt = Date()
        let style: NSWindow.StyleMask = panelMode ? [.titled, .nonactivatingPanel, .utilityWindow] : [.titled]
        let shown: NSWindow = panelMode
            ? NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 140), styleMask: style, backing: .buffered, defer: false)
            : NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 140), styleMask: style, backing: .buffered, defer: false)
        shown.title = "確認用の承認"
        shown.level = panelMode ? .floating : .normal
        shown.isReleasedWhenClosed = false
        let content = NSView(frame: shown.contentRect(forFrameRect: shown.frame))
        content.addSubview(label("https://example.com へ「架空の項目」を入力します。キーボードの Tab、スペース、Return、Esc で操作できるか試してください。",
                                 frame: NSRect(x: 16, y: 60, width: 348, height: 64)))
        let approve = NSButton(title: "承認", target: self, action: #selector(approve))
        approve.frame = NSRect(x: 270, y: 14, width: 96, height: 32)
        approve.keyEquivalent = "\r"
        let cancel = NSButton(title: "キャンセル", target: self, action: #selector(cancel))
        cancel.frame = NSRect(x: 164, y: 14, width: 96, height: 32)
        cancel.keyEquivalent = "\u{1b}"
        content.addSubview(approve)
        content.addSubview(cancel)
        shown.contentView = content
        shown.center()
        window = shown
        if !panelMode { NSApp.activate() }
        shown.makeKeyAndOrderFront(nil)
        center.postNotificationName(.init("org.izawa.spike.chromecheck.shown"), object: id, userInfo: nil, deliverImmediately: true)
        // 0.5秒後の状態を、この要求の画面がまだ開いているときだけ測る。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.request == id, let window = self.window, window === shown else { return }
            let front = NSWorkspace.shared.frontmostApplication
            self.measured.merge(["measured": true, "appActive": NSApp.isActive, "windowKey": window.isKeyWindow,
                                 "frontmostAfter": front?.bundleIdentifier ?? ""]) { $1 }
        }
        // ホストは2分で待つのをやめるので、それより前に画面を閉じて、次の試行に残さない。
        DispatchQueue.main.asyncAfter(deadline: .now() + 110) { [weak self] in
            guard let self, self.request == id, self.window === shown else { return }
            self.finish("timeout")
        }
    }

    @objc func approve() { finish("approve") }
    @objc func cancel() { finish("cancel") }

    func finish(_ choice: String) {
        guard let shown = window else { return }
        // 閉じる前の状態を読む。隠したあとでは、画面がキーボードの入力を受けていないことになる。
        let activeAtClose = NSApp.isActive, keyAtClose = shown.isKeyWindow
        window = nil
        shown.orderOut(nil)
        // 前に出す方式では、閉じたら元のアプリ（Chrome）に前面を譲る。
        var returned = "not_needed"
        if !panelMode, let previous, previous != NSRunningApplication.current {
            NSApp.yieldActivation(to: previous)
            returned = previous.activate() ? "requested" : "refused"
        }
        var info = measured
        info["appActiveAtClose"] = activeAtClose
        info["windowKeyAtClose"] = keyAtClose
        info["closedAfterMs"] = Int(Date().timeIntervalSince(shownAt) * 1000)
        info["mode"] = panelMode ? "panel" : "activate"
        info["choice"] = choice
        info["returnToPrevious"] = returned
        center.postNotificationName(.init("org.izawa.spike.chromecheck.answer"), object: request, userInfo: info, deliverImmediately: true)
    }
}
