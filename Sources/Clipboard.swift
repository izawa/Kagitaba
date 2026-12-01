import AppKit

/// コピーした秘密の値を、一定時間後とロック時に消す。
/// ほかのアプリがクリップボードを書き換えたあとは、その内容を消さない。
@MainActor
final class Clipboard {
    nonisolated static let lifetime: Duration = .seconds(30)
    // クリップボード管理アプリに履歴へ残さないよう求める慣習的な型（nspasteboard.org）。
    nonisolated private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    private let pasteboard: NSPasteboard
    private let lifetime: Duration
    private var copiedChange: Int?
    private var expiry: Task<Void, Never>?

    init(pasteboard: NSPasteboard = .general, lifetime: Duration = Clipboard.lifetime) {
        self.pasteboard = pasteboard
        self.lifetime = lifetime
    }

    @discardableResult
    func copy(_ value: String) -> Bool {
        // ユニバーサルクリップボードでほかの端末へ渡さず、履歴アプリにも文字列だけの状態を見せない。
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        guard item.setString(value, forType: .string), item.setData(Data(), forType: Self.concealed),
              pasteboard.writeObjects([item]) else { return false }
        track()
        return true
    }

    var changeCount: Int { pasteboard.changeCount }

    /// Kagitaba の画面から標準の方法でコピーした内容（コピー元の文字列を特定できなかったもの。項目のタイトルなど）も、
    /// 同じ期限とロックで消し、秘匿の型を足す。秘密を表示する欄のコピーは、KagitabaApplication が最初から copy と同じ方法で書く。
    /// 呼び出し側は、Kagitaba の操作で書き込まれたことを changeCount で確かめてから呼ぶ。
    func adoptCurrentContents() {
        guard pasteboard.changeCount != copiedChange, pasteboard.types?.isEmpty == false else { return }
        pasteboard.addTypes([Self.concealed], owner: nil)
        pasteboard.setData(Data(), forType: Self.concealed)
        track()
    }

    private func track() {
        copiedChange = pasteboard.changeCount
        expiry?.cancel()
        expiry = Task { [weak self, lifetime] in
            try? await Task.sleep(for: lifetime)
            if !Task.isCancelled { self?.clear() }
        }
    }

    func clear() {
        expiry?.cancel()
        expiry = nil
        if let copiedChange, pasteboard.changeCount == copiedChange { pasteboard.clearContents() }
        copiedChange = nil
    }
}
