import SwiftUI

struct AttachmentSection: View {
    @ObservedObject var session: VaultSession
    let attachments: [VaultAttachment]

    var body: some View {
        if !attachments.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label("添付ファイル（\(attachments.count)）", systemImage: "paperclip").font(.headline)
                ForEach(attachments) { file in
                    HStack {
                        Text(verbatim: file.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if file.available {
                            Button(file.hasCandidate ? "復号候補をプレビュー" : "プレビュー") { session.preview = file }
                            if session.current?.shelf != .trash {
                                Button("書き出す…") { session.exportAttachment(file) }
                            }
                        } else {
                            Text(file.source == .invalid ? "添付の形式が不正です" : "復号候補なし").foregroundStyle(.secondary)
                        }
                    }
                }
            }.padding(.vertical, 12)
            Divider()
        }
    }
}

struct AttachmentEditor: View {
    @ObservedObject var session: VaultSession
    @ObservedObject var draft: Draft

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("添付ファイル", systemImage: "paperclip").font(.headline)
                Spacer()
                Button("ファイルを追加…") { session.chooseAttachment() }
            }
            ForEach(draft.savedAttachments.filter { !draft.removedAttachments.contains($0.id) }) { file in
                HStack {
                    Text(verbatim: file.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if file.source == .vault {
                        Button("取り除く…") { session.confirmRemoval(file) }
                    } else {
                        Text(file.source == .invalid ? "添付の形式が不正です" : "1Password から移した添付").foregroundStyle(.secondary)
                    }
                }
            }
            ForEach(draft.addedAttachments) { file in
                HStack {
                    Text(verbatim: file.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("取り除く") { draft.removeAttachment(file) }
                }
            }
        }.padding(.trailing, 14)
    }
}

struct AttachmentPreviewView: View {
    @Environment(\.dismiss) private var dismiss
    let file: VaultAttachment
    @State private var renderer: AttachmentRenderer
    @State private var pageNumber = 1
    @State private var result: CandidatePage?

    init(file: VaultAttachment, record: Data) {
        self.file = file
        _renderer = State(initialValue: AttachmentRenderer(record: record))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: file.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    if file.hasCandidate {
                        Text("未照合の復号候補").font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            Group {
                if let result {
                    switch result.content {
                    case .image(let image):
                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                            .accessibilityLabel("添付のプレビュー")
                    case .text(let text):
                        SelectableText(text: text, monospaced: false)
                    case .bytes(let dump):
                        SelectableText(text: dump, monospaced: true)
                    case .notice(let message):
                        Text(message).foregroundStyle(.secondary)
                    }
                } else { ProgressView("読み込み中") }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let result {
                HStack {
                    Text(result.caption).foregroundStyle(.secondary)
                    Spacer()
                    if result.pageCount > 1 {
                        Button("前へ") { pageNumber -= 1 }.disabled(pageNumber == 1)
                        Text("\(pageNumber) / \(result.pageCount)").monospacedDigit()
                        Button("次へ") { pageNumber += 1 }.disabled(pageNumber == result.pageCount)
                    }
                }
            }
        }.padding(20).frame(minWidth: 520, idealWidth: 680, minHeight: 360, idealHeight: 510)
        .task(id: pageNumber) {
            result = nil
            let rendered = await renderer.page(pageNumber)
            if !Task.isCancelled { result = rendered }
        }
    }
}

/// 選んでコピーできる読み取り専用の文。SwiftUI の選べる Text は NSTextView ではないので、
/// 標準のコピーが平文をそのままクリップボードに書いてしまう。NSTextView なら、KagitabaApplication が
/// コピーボタンと同じ方法（ほかの端末に渡さず、秘匿の型を付ける）で書き込む。monospaced では折り返さない。
private struct SelectableText: NSViewRepresentable {
    let text: String
    let monospaced: Bool

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.drawsBackground = false
        view.font = monospaced ? .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular) : .systemFont(ofSize: NSFont.systemFontSize)
        scroll.drawsBackground = false
        if monospaced {
            scroll.hasHorizontalScroller = true
            view.isHorizontallyResizable = true
            view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            view.textContainer?.widthTracksTextView = false
            view.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
        view.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        if let view = scroll.documentView as? NSTextView, view.string != text { view.string = text }
    }
}
