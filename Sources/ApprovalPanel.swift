import AppKit

/// ブラウザへの入力の承認の画面。Chrome から前面を奪わずにキーボードの入力を受けられるよう、
/// アプリを前に出さないパネルで出す。既定のボタンは「キャンセル」で、Return と Esc はどちらも取り消しになる。
/// 承認はマウス（キーボードナビゲーションを入れた環境では Tab）で選ぶ（docs/browser-extension.md の「承認の画面の出し方」）。
@MainActor
final class ApprovalPanel: NSObject {
    /// BrowserApproval に渡す ApprovalPresenter。
    static func present(_ request: ApprovalRequest, _ done: @escaping @MainActor (Int?) -> Void) -> @MainActor () -> Void {
        let panel = ApprovalPanel(request: request, done: done)
        panel.show()
        return { panel.close() }
    }

    private let request: ApprovalRequest
    private var done: (@MainActor (Int?) -> Void)?
    private let window: CancelPanel
    private var choice: NSPopUpButton?

    private init(request: ApprovalRequest, done: @escaping @MainActor (Int?) -> Void) {
        self.request = request
        self.done = done
        window = CancelPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 10),
                             styleMask: [.titled, .nonactivatingPanel, .utilityWindow], backing: .buffered, defer: false)
        super.init()
        window.title = "Kagitaba"
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.onCancel = { [weak self] in self?.finish(nil) }
        window.contentView = content()
    }

    private func label(_ text: String, bold: Bool = false) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        if bold { field.font = .boldSystemFont(ofSize: NSFont.systemFontSize) }
        // 幅を固定し、パネルの幅（左右の余白を含めて420）と折り返しの位置を決める。
        field.preferredMaxLayoutWidth = 380
        field.widthAnchor.constraint(equalToConstant: 380).isActive = true
        return field
    }

    private func content() -> NSView {
        var rows: [NSView] = [label("Chrome のページに入力しようとしています。自分で Kagitaba のボタンを押した直後でなければ、キャンセルしてください。"),
                              label(request.origin.text, bold: true)]
        let cancel = NSButton(title: "キャンセル", target: self, action: #selector(cancelPressed))
        cancel.keyEquivalent = "\r"
        var buttons: [NSView] = []
        if request.candidates.isEmpty {
            rows.append(label("このオリジンに一致する項目はありません。項目のウェブサイトを直すときは、オリジンをコピーして項目の編集画面に貼り付けてください。"))
            buttons = [NSButton(title: "オリジンをコピー", target: self, action: #selector(copyOrigin)), cancel]
        } else {
            if request.candidates.count == 1, let only = request.candidates.first {
                // 長い名前でパネルが画面より高くならないよう、2行で打ち切る。ユーザー名は省かれないよう別の行に出す。
                for text in ["入力する項目：\(only.title)", "ユーザー名：\(only.username)"] {
                    let line = label(text)
                    line.maximumNumberOfLines = 2
                    line.lineBreakMode = .byTruncatingTail
                    rows.append(line)
                }
            } else {
                // 表示名が重なっても取り違えないよう、各項目に候補の添字を持たせる（addItems(withTitles:) は同名を一つにまとめる）。
                let popup = NSPopUpButton()
                for (index, candidate) in request.candidates.enumerated() {
                    let item = NSMenuItem(title: "\(candidate.title)（\(candidate.username)）", action: nil, keyEquivalent: "")
                    item.tag = index
                    popup.menu?.addItem(item)
                }
                // 長い名前でパネルが広がりすぎないよう、幅に上限を設けて途中を省く。
                (popup.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingMiddle
                popup.widthAnchor.constraint(lessThanOrEqualToConstant: 380).isActive = true
                choice = popup
                rows += [label("入力する項目を選んでください。"), popup]
            }
            buttons = [cancel, NSButton(title: "承認", target: self, action: #selector(approvePressed))]
        }
        let buttonRow = NSStackView(views: buttons)
        buttonRow.spacing = 12
        let stack = NSStackView(views: rows + [buttonRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.setCustomSpacing(20, after: rows.last!)
        return stack
    }

    private func show() {
        window.setContentSize(window.contentView!.fittingSize)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    /// 画面を閉じる。閉じたあとの操作は伝えない。
    private func close() {
        done = nil
        window.orderOut(nil)
        window.close()
    }

    private func finish(_ row: Int?) {
        let callback = done
        close()
        callback?(row)
    }

    @objc private func cancelPressed() { finish(nil) }

    @objc private func approvePressed() {
        let index = choice.map { $0.selectedItem?.tag ?? -1 } ?? 0
        finish(request.candidates.indices.contains(index) ? request.candidates[index].row : nil)
    }

    /// オリジンは秘密ではないので、通常のコピーで書き込む。
    @objc private func copyOrigin() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(request.origin.text, forType: .string)
    }
}

/// Esc（cancelOperation）で取り消せるパネル。
private final class CancelPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}
