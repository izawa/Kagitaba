import SwiftUI

/// 「バックアップから項目を取り込む…」。この Mac のバックアップから世代を選び、項目を選んで、今の名簿で新しい世代として保存する。
struct SharedBackupImportView: View {
    @ObservedObject var session: VaultSession
    @State private var names: [String] = []
    /// 選んだ項目の行番号。項目を選ぶと、その項目の添付もまとめて取り込む。
    @State private var selected: Set<Int> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("バックアップから項目を取り込む").font(.headline)
            if let source = session.backupSource {
                Text("バックアップの第\(source.latest.generation)世代から、取り込む項目を選んでください。取り込んだ項目は新しい項目として足され、今のメンバー全員が読めるようになります。今の項目は変わりません。")
                    .fixedSize(horizontal: false, vertical: true)
                List(source.document.entries) { entry in
                    Toggle(isOn: Binding(get: { selected.contains(entry.id) },
                                         set: { if $0 { selected.insert(entry.id) } else { selected.remove(entry.id) } })) {
                        let attachments = source.document.linkedAttachments[entry.id]?.count ?? 0
                        Text(entry.title + (entry.deleted ? "（ゴミ箱）" : "") + (attachments > 0 ? "　添付 \(attachments)件" : ""))
                    }
                }.scrollIndicators(.visible).frame(height: 260)
            } else {
                Text("この Mac のバックアップを選んでください。新しい順に並んでいます。").fixedSize(horizontal: false, vertical: true)
                if names.isEmpty { Text("バックアップはありません。").foregroundStyle(.secondary) }
                List(names, id: \.self) { name in
                    HStack {
                        Text(name).font(.callout.monospaced())
                        Spacer()
                        Button("開く") { session.loadBackup(name) }.disabled(session.busy)
                    }
                }.scrollIndicators(.visible).frame(height: 260)
            }
            if let problem = session.importProblem { Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("キャンセル") { session.endSharedOperation() }.keyboardShortcut(.cancelAction)
                if let source = session.backupSource {
                    Button("取り込んで保存") {
                        let selections = selected.sorted().map { row in
                            ImportSelection(itemRow: row, attachmentRows: Set((source.document.linkedAttachments[row] ?? []).map(\.id)))
                        }
                        session.importFromBackup(selections)
                    }
                    .keyboardShortcut(.defaultAction).disabled(selected.isEmpty || session.busy)
                }
            }
        }
        .padding(24).frame(width: 560)
        .onAppear { names = session.sharedBackupNames() }
    }
}
