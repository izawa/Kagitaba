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
                        if file.hasCandidate {
                            Button("復号候補をプレビュー") { session.preview = file }
                        } else {
                            Text("復号候補なし").foregroundStyle(.secondary)
                        }
                    }
                }
            }.padding(.vertical, 12)
            Divider()
        }
    }
}

struct AttachmentPreviewView: View {
    @Environment(\.dismiss) private var dismiss
    let name: String
    @State private var renderer: AttachmentRenderer
    @State private var pageNumber = 1
    @State private var result: CandidatePage?

    init(name: String, record: Data) {
        self.name = name
        _renderer = State(initialValue: AttachmentRenderer(record: record))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: name).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text("未照合の復号候補").font(.callout).foregroundStyle(.secondary)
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
