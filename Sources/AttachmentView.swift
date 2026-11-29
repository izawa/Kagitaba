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
                        ScrollView { Text(verbatim: text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    case .bytes(let dump):
                        ScrollView([.horizontal, .vertical]) { Text(verbatim: dump).font(.system(.body, design: .monospaced)).textSelection(.enabled) }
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
