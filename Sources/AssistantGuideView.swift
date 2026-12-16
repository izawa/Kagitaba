import AppKit
import SwiftUI

/// 「利用マニュアル…」のウインドウ。Kagitaba には通読するマニュアルが無いので、利用者の AI アシスタントへの頼み方を、
/// このビルドのバージョンと入口（`ASSISTANTS.md`）の URL を入れて渡す。
struct AssistantGuideView: View {
    @State private var copied = false

    /// バージョンと署名は動いているあいだ変わらないので、一度だけ作る。
    private static let prompt: String = {
        let info = Bundle.main.infoDictionary ?? [:]
        return AssistantGuide.prompt(version: info["CFBundleShortVersionString"] as? String ?? "?",
                                     commit: info["KagitabaCommit"] as? String ?? "?",
                                     released: AppUpdate.runningIsDeveloperID())
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Kagitaba には、通読するマニュアルがありません。お使いの AI アシスタントに次の文面を渡し、最後の行にしたいことを書き足してください。AI アシスタントが、このバージョンの資料を読んで答えます。")
                .fixedSize(horizontal: false, vertical: true)
            Text(Self.prompt)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            Text("保管庫のファイル、パスフレーズ、パスワード、秘密が映ったスクリーンショットは、AI アシスタントに渡さないでください。")
                .font(.callout)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Web のページを読める AI アシスタントで使ってください。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                if copied {
                    Text("コピーしました")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Button {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(Self.prompt, forType: .string)
                } label: {
                    Label("文面をコピー", systemImage: "doc.on.doc")
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onDisappear { copied = false }
    }
}
