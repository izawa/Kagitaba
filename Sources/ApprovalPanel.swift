import AppKit

/// ブラウザへの入力の承認の画面。Chrome から前面を奪わずにキーボードの入力を受けられるよう、
/// アプリを前に出さないパネルで出す。既定のボタンは「キャンセル」で、Return と Esc はどちらも取り消しになる。
/// 承認はマウス（キーボードナビゲーションを入れた環境では Tab）で選ぶ（docs/browser-extension.md の「承認の画面の出し方」）。
/// 一致する項目がないときは、このオリジンを既存の項目のログイン先に加えられる（「一致しなかったオリジンを項目に加える」）。
/// 「承認」などの秘密に関わるボタンは、中身を出してから、またはパネルが入力を受け直してから1秒は押せない。
/// 要求元がパネルを出す時機を操って、別のパネルに向けたクリックや Chrome に向けたキー入力で承認させないためである。
@MainActor
final class ApprovalPanel: NSObject, NSSearchFieldDelegate, NSWindowDelegate {
    /// BrowserApproval に渡す ApprovalPresenter。
    static func present(_ request: ApprovalRequest, _ done: @escaping @MainActor (ApprovalAnswer) -> Bool) -> @MainActor () -> Void {
        let panel = ApprovalPanel(request: request, done: done)
        panel.show()
        // 期限切れ、ロック、連携を切ったときに閉じる。利用者が Kagitaba を使っている最中かもしれないので、前面は動かさない。
        return { panel.close(returningFocus: false) }
    }

    /// 表示中のパネル。オリジンを加えたあとは BrowserApproval が手放すので、閉じるまでここで保持する。
    private static var shown: [ApprovalPanel] = []
    private static let width: CGFloat = 380
    private static let choose = "加える先の項目を選んでください"
    /// 中身を出してから、秘密に関わるボタンを押せるようになるまでの間。
    private static let armingDelay: Duration = .seconds(1)

    private let request: ApprovalRequest
    private var done: (@MainActor (ApprovalAnswer) -> Bool)?
    private let window: CancelPanel
    private var choice: NSPopUpButton?
    private var target: NSPopUpButton?
    private var targetDetail: NSTextField?
    private var addButton: NSButton?
    /// 加える先として選べる項目。「既存の項目に加える…」を押したときに読み、加えたら消す。
    private var addable: [LoginCandidate] = []
    private var filtered: [LoginCandidate] = []
    /// 画面を出したときに前面だったアプリ。閉じたときに前面を返す。
    private var previous: NSRunningApplication?
    /// 押せない間を置くボタン（承認、既存の項目に加える…、加える）。中身を作り直すたびに入れ替える。
    private var armable: [ArmedButton] = []
    /// 押せない間が過ぎたか。
    private var armed = false
    /// 押せない間の世代。中身の差し替えや入力の受け直しで増やし、古いタイマーを無視する。
    private var arming = 0

    private init(request: ApprovalRequest, done: @escaping @MainActor (ApprovalAnswer) -> Bool) {
        self.request = request
        self.done = done
        window = CancelPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width + 40, height: 10),
                             styleMask: [.titled, .nonactivatingPanel, .utilityWindow], backing: .buffered, defer: false)
        super.init()
        window.title = "Kagitaba"
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.onCancel = { [weak self] in self?.cancelPressed() }
        window.delegate = self
    }

    // MARK: 部品

    private func label(_ text: String, bold: Bool = false, lines: Int = 0) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.isSelectable = false
        if bold { field.font = .boldSystemFont(ofSize: NSFont.systemFontSize) }
        // 幅を固定し、パネルの幅（左右の余白を含めて420）と折り返しの位置を決める。
        field.preferredMaxLayoutWidth = Self.width
        field.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        if lines > 0 {
            // 長い名前でパネルが画面より高くならないよう、行数で打ち切る。
            field.maximumNumberOfLines = lines
            field.lineBreakMode = .byTruncatingTail
        }
        return field
    }

    private func button(_ title: String, _ action: Selector, isDefault: Bool = false) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        if isDefault { button.keyEquivalent = "\r" }
        return button
    }

    /// 押せない間を置くボタン。
    private func armedButton(_ title: String, _ action: Selector) -> ArmedButton {
        ArmedButton(title: title, target: self, action: action)
    }

    /// 長い名前でパネルが広がりすぎないよう、幅に上限を設けて途中を省くポップアップ。
    private func popup(_ candidates: [LoginCandidate], selecting row: Int? = nil) -> NSPopUpButton {
        let popup = NSPopUpButton()
        (popup.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingMiddle
        popup.widthAnchor.constraint(lessThanOrEqualToConstant: Self.width).isActive = true
        fill(popup, candidates)
        if let row, let index = candidates.firstIndex(where: { $0.row == row }) { popup.selectItem(withTag: index) }
        return popup
    }

    /// ポップアップの項目を作り直す。表示名が重なっても取り違えないよう、tag に添字を持たせる（addItems(withTitles:) は同名を一つにまとめる）。
    /// placeholder を渡すと、何も選んでいない状態（tag は -1）を先頭に置く。
    private func fill(_ popup: NSPopUpButton, _ candidates: [LoginCandidate], placeholder: String? = nil) {
        popup.removeAllItems()
        if let placeholder {
            let item = NSMenuItem(title: placeholder, action: nil, keyEquivalent: "")
            item.tag = -1
            popup.menu?.addItem(item)
        }
        for (index, candidate) in candidates.enumerated() {
            let item = NSMenuItem(title: "\(candidate.title)（\(candidate.username)）", action: nil, keyEquivalent: "")
            item.tag = index
            popup.menu?.addItem(item)
        }
    }

    /// 縦に並べた中身でパネルを作り直す。armable のボタンは、押せない間を置き直す。first はキーボードの最初の入力先。
    private func layout(_ rows: [NSView], buttons: [NSView], armable: [ArmedButton] = [], first: NSView? = nil) {
        self.armable = armable
        disarm()
        let buttonRow = NSStackView(views: buttons)
        buttonRow.spacing = 12
        let stack = NSStackView(views: rows + [buttonRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.setCustomSpacing(20, after: rows.last!)
        window.contentView = stack
        window.setContentSize(stack.fittingSize)
        window.makeFirstResponder(first ?? buttons.first)
        // 入力を受けている最中に中身を差し替えたときは、ここから数え直す。出したときは、入力を受けた時点から数える。
        if window.isKeyWindow { arm() }
    }

    // MARK: 押せない間

    /// 秘密に関わるボタンをすぐ押せなくする。
    private func disarm() {
        arming += 1
        armed = false
        for button in armable { button.armedAt = .infinity }
        refreshEnabled()
    }

    /// 押せない間を置いてから、押せるようにする。押せるようになった時刻より前に始まった押下は、ボタンが受け付けない。
    private func arm() {
        disarm()
        let generation = arming
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.armingDelay)
            guard let self, self.arming == generation else { return }
            self.armed = true
            let now = ProcessInfo.processInfo.systemUptime
            for button in self.armable { button.armedAt = now }
            self.refreshEnabled()
        }
    }

    /// ボタンを押せるかを、押せない間と、加える先を選んだかで決める。
    private func refreshEnabled() {
        for button in armable { button.isEnabled = armed && (button !== addButton || selectedTarget != nil) }
    }

    /// 入力を受け直したときは数え直す。そのきっかけになったクリックでは押せない。
    func windowDidBecomeKey(_ notification: Notification) { arm() }
    /// 入力を受けなくなったら、すぐ押せなくする。
    func windowDidResignKey(_ notification: Notification) { disarm() }

    private var intro: [NSView] {
        [label("Chrome のページに入力しようとしています。自分で Kagitaba のボタンを押した直後でないときや、下のアドレスと Chrome のアドレスバーがドメインとポート番号まで同じでないときは、キャンセルしてください。"),
         label(request.origin.text, bold: true)]
    }

    // MARK: 画面の状態

    /// 承認、または一致する項目がないことを示す最初の画面。
    private func showApproval() {
        var rows = intro
        let cancel = button("キャンセル", #selector(cancelPressed), isDefault: true)
        guard !request.candidates.isEmpty else {
            let copy = button("アドレスをコピー", #selector(copyOrigin))
            guard request.canModify else {
                rows.append(label("このアドレスに一致する項目はありません。"))
                return layout(rows, buttons: [cancel, copy])
            }
            rows.append(label(request.suggested.isEmpty
                ? "このアドレスに一致する項目はありません。正規のログイン先だと確かめられたときは、既存の項目にこのアドレスを加えるか、このアドレスをウェブサイトにした新しい項目を作れます。"
                : "1Password からデータ移行した項目に、ウェブサイトがこのアドレスと同じものがあります。データ移行したままのログイン情報は、偽のサイトに入力してしまわないよう、自分で加えるまでは入力の候補に出しません。その項目で入力したいときは、「既存の項目に加える…」で候補に加えてから、Chrome でもう一度 Kagitaba のボタンを押してください。"))
            let adding = armedButton("既存の項目に加える…", #selector(showAdding))
            let creating = armedButton("新しい項目を作る…", #selector(createPressed))
            return layout(rows, buttons: [cancel, adding, creating, copy], armable: [adding, creating])
        }
        switch request.fields {
        case .both: break
        case .username: rows.append(label("ユーザー名だけを入力します（パスワードは次の画面で改めて承認します）。"))
        case .password: rows.append(label("パスワードだけを入力します。"))
        }
        if request.candidates.count == 1, let only = request.candidates.first {
            // ユーザー名は省かれないよう別の行に出す。
            rows += [label("入力する項目：\(only.title)", lines: 2), label("ユーザー名：\(only.username)", lines: 2)]
        } else {
            let list = popup(request.candidates, selecting: request.preselected)
            choice = list
            rows += [label("入力する項目を選んでください。"), list]
        }
        let approve = armedButton("承認", #selector(approvePressed))
        guard request.canModify else { return layout(rows, buttons: [cancel, approve], armable: [approve]) }
        // 同じサイトで別のアカウントを作ったときのために、候補があっても新しい項目を作れるようにする。
        let creating = armedButton("新しい項目を作る…", #selector(createPressed))
        guard !request.suggested.isEmpty else { return layout(rows, buttons: [cancel, approve, creating], armable: [approve, creating]) }
        // 同じサイトの移行した項目で、まだ確かめていないものがあれば、加えられるようにする。
        rows.append(label("候補にない別のアカウントで入力したいときは、「既存の項目に加える…」を押してください。1Password からデータ移行した項目のうち、ウェブサイトがこのアドレスと同じものを、入力の候補に加えられます。データ移行したままのログイン情報は、偽のサイトに入力してしまわないよう、自分で加えるまでは候補に出しません。"))
        let adding = armedButton("既存の項目に加える…", #selector(showAdding))
        layout(rows, buttons: [cancel, approve, adding, creating], armable: [approve, adding, creating])
    }

    /// このオリジンを加える先の項目を選ぶ画面。
    @objc private func showAdding() {
        guard request.canModify, armed else { return }
        let search = NSSearchField()
        search.placeholderString = "項目名、ユーザー名、ウェブサイトで絞り込む"
        search.delegate = self
        search.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        addable = request.loadAddable()
        filtered = addable
        let list = NSPopUpButton()
        (list.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingMiddle
        list.widthAnchor.constraint(lessThanOrEqualToConstant: Self.width).isActive = true
        fill(list, filtered, placeholder: Self.choose)
        // 移行元のデータで一致する項目が一つなら、それを選んでおく。
        if request.suggested.count == 1, let index = filtered.firstIndex(where: { $0.row == request.suggested[0] }) { list.selectItem(withTag: index) }
        list.target = self
        list.action = #selector(targetChanged)
        target = list
        let detail = label("", lines: 2)
        targetDetail = detail
        let rows: [NSView] = [label("次のアドレスを、選んだ項目のログイン先に加えます。アドレスが Chrome のアドレスバーとドメインとポート番号まで同じで、そのアカウントの正規のログイン先だと確かめてください。"),
                              label(request.origin.text, bold: true), search, list, detail]
        let add = armedButton("加える", #selector(addPressed))
        addButton = add
        layout(rows, buttons: [button("キャンセル", #selector(cancelPressed), isDefault: true), add], armable: [add], first: search)
        targetChanged()
    }

    /// 加えた結果を示す画面。今回の要求は取り消しになっている。
    private func showResult(_ added: Bool, _ item: LoginCandidate) {
        let text = added
            ? "「\(item.title)」に \(request.origin.text) を加えました。Kagitaba で保管庫を保存してください（⌘S）。入力するには、Chrome でもう一度 Kagitaba のボタンを押してください。"
            : "加えられませんでした。承認の期限が切れたか、保管庫が変わった可能性があります。"
        layout([label(text)], buttons: [button("閉じる", #selector(closePressed), isDefault: true)])
    }

    // MARK: 操作

    func controlTextDidChange(_ notification: Notification) {
        guard let search = notification.object as? NSSearchField, let target else { return }
        let query = search.stringValue
        filtered = query.isEmpty ? addable : addable.filter {
            [$0.title, $0.username, $0.website].contains { $0.localizedCaseInsensitiveContains(query) }
        }
        // 絞り込みで並びが変わるので、選び直してもらう（先頭の項目を黙って選ばない）。
        fill(target, filtered, placeholder: Self.choose)
        targetChanged()
    }

    @objc private func targetChanged() {
        guard let detail = targetDetail else { return }
        refreshEnabled()
        if let item = selectedTarget {
            detail.stringValue = "現在のウェブサイト：" + (item.website.isEmpty ? "（なし）" : item.website)
        } else {
            detail.stringValue = filtered.isEmpty ? "加える先にできる項目がありません。" : "加える先の項目を選んでください。"
        }
    }

    private var selectedTarget: LoginCandidate? {
        guard let tag = target?.selectedItem?.tag, filtered.indices.contains(tag) else { return nil }
        return filtered[tag]
    }

    private func show() {
        Self.shown.append(self)
        // 保管庫を自動で開いたあとは Kagitaba 自身が前面にいるので、開く前に前面だった Chrome を返す先にする。
        previous = request.returnTo ?? NSWorkspace.shared.frontmostApplication
        showApproval()
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    /// 画面を閉じる。閉じたあとの操作は伝えない。すでに閉じていれば何もしない。
    /// returningFocus は、利用者がこの画面のボタンで閉じたとき。検索欄への入力などで Kagitaba が前面になっていれば、
    /// 出したときに前面だったアプリ（Chrome）に返す。返さないと Chrome のウインドウが最前面に戻らず、拡張機能が入力を取り消す。
    private func close(returningFocus: Bool) {
        guard Self.shown.contains(where: { $0 === self }) else { return }
        done = nil
        window.orderOut(nil)
        window.close()
        Self.shown.removeAll { $0 === self }
        // 出したときに前面だったのが Kagitaba 自身だったとき（Chrome の要求で裏で起動し、Touch ID で保管庫を開いたときなど）は、
        // 要求を送った Chrome に返す。返さないと、拡張機能が Chrome の前面を待つあいだに承認が失効する。
        if returningFocus { returnFocus(to: previous) }
    }

    /// 操作を伝えてから閉じる。
    private func finish(_ answer: ApprovalAnswer) {
        let callback = done
        close(returningFocus: true)
        _ = callback?(answer)
    }

    @objc private func cancelPressed() { done == nil ? close(returningFocus: true) : finish(.cancel) }
    @objc private func closePressed() { close(returningFocus: true) }

    @objc private func approvePressed() {
        guard armed else { return }
        let index = choice.map { $0.selectedItem?.tag ?? -1 } ?? 0
        finish(request.candidates.indices.contains(index) ? .approve(row: request.candidates[index].row) : .cancel)
    }

    @objc private func addPressed() {
        guard request.canModify, armed, let item = selectedTarget, let callback = done else { return }
        // 結果を示すまで画面は閉じない。要求は取り消しになる。結果の画面は、ロックや連携を切ったときに BrowserApproval が閉じる。
        done = nil
        let added = callback(.addOrigin(row: item.row, uuid: item.uuid))
        // 結果の画面に要らない一覧と項目の情報は手放す。
        addable = []
        filtered = []
        target = nil
        targetDetail = nil
        addButton = nil
        showResult(added, item)
    }

    /// このオリジンをウェブサイトにした新しい項目の下書きを、Kagitaba で開く。要求は取り消しになる。
    /// 開けたら Chrome に前面を返さずに閉じ（Kagitaba が前に出る）、開けなければ理由を示す。
    @objc private func createPressed() {
        guard request.canModify, armed, let callback = done else { return }
        done = nil
        let created = callback(.createItem)
        // ロックなどで、すでに閉じていれば何もしない。
        guard Self.shown.contains(where: { $0 === self }) else { return }
        if created {
            close(returningFocus: false)
        } else {
            layout([label("新しい項目を作れませんでした。Kagitaba で保管庫を開き、編集画面などを閉じてから、もう一度試してください。")],
                   buttons: [button("閉じる", #selector(closePressed), isDefault: true)])
        }
    }

    /// オリジンは秘密ではないので、通常のコピーで書き込む。
    @objc private func copyOrigin() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(request.origin.text, forType: .string)
    }
}

/// Kagitaba が前面にいれば、previous（なければ Chrome）に前面を返す。
@MainActor
private func returnFocus(to previous: NSRunningApplication?) {
    guard NSWorkspace.shared.frontmostApplication == NSRunningApplication.current,
          let target = previous.flatMap({ $0 == NSRunningApplication.current ? nil : $0 })
            ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").first else { return }
    NSApp.yieldActivation(to: target)
    target.activate()
}

/// 指紋が通ってから承認の画面が出るまで（復号に2秒ほどかかる）、保管庫を開いていることを示すパネル。
/// 秘密も承認のボタンも出さない。Return と Esc は、どちらも取り消しになる。
@MainActor
final class OpeningPanel: NSObject {
    /// BrowserApproval に渡す OpeningPresenter。
    static func present(_ returnTo: NSRunningApplication?, _ cancel: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
        let panel = OpeningPanel(returnTo: returnTo, cancel: cancel)
        // 閉じる関数がパネルを保持する。
        return { panel.window.close() }
    }

    private let window = CancelPanel(contentRect: .zero, styleMask: [.titled, .nonactivatingPanel, .utilityWindow], backing: .buffered, defer: false)
    private let returnTo: NSRunningApplication?
    private let cancel: @MainActor () -> Void

    private init(returnTo: NSRunningApplication?, cancel: @escaping @MainActor () -> Void) {
        self.returnTo = returnTo
        self.cancel = cancel
        super.init()
        window.title = "Kagitaba"
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.onCancel = { [weak self] in self?.cancelPressed() }
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        let button = NSButton(title: "キャンセル", target: self, action: #selector(cancelPressed))
        button.keyEquivalent = "\r"
        let row = NSStackView(views: [spinner, NSTextField(labelWithString: "保管庫を開いています…"), button])
        row.spacing = 12
        row.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        window.contentView = row
        window.setContentSize(row.fittingSize)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func cancelPressed() {
        cancel()
        returnFocus(to: returnTo)
    }
}

/// Esc（cancelOperation）で取り消せるパネル。
private final class CancelPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

/// 押せるようになった時刻（armedAt、システムの起動からの秒数）より前に始まった押下と、キーの繰り返しを受け付けないボタン。
/// 押せない間に押し始めて、押せるようになってから離すことで承認させないためである。
private final class ArmedButton: NSButton {
    var armedAt: TimeInterval = .infinity

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, event.timestamp >= armedAt else { return }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled, !event.isARepeat, event.timestamp >= armedAt else { return }
        super.keyDown(with: event)
    }
}
