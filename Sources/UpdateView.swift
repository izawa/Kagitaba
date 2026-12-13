import AppKit
import SwiftUI

/// 「アップデートを確認…」のウインドウ。選ぶたびに一度確かめ、裏では何もしない。
struct UpdateView: View {
    @ObservedObject var updater: UpdateController
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            content
        }
        .padding(20)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var content: some View {
        switch updater.phase {
        case .idle, .checking:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("GitHub で公開中のバージョンを確かめています…")
            }
            buttons { Button("閉じる", action: close) }
        case .upToDate(let version):
            header("最新のバージョンです", systemImage: "checkmark.circle.fill", color: .green)
            Text("お使いの Kagitaba \(version) は、公開中の最新のバージョンと同じです。")
            buttons { Button("閉じる", action: close).keyboardShortcut(.defaultAction) }
        case .localNewer(let current, let latest):
            header("公開中のものより新しいバージョンです", systemImage: "hammer.circle.fill", color: .secondary)
            Text("お使いの Kagitaba \(current) は、公開中の最新のバージョン \(latest) より新しいビルドです。")
            buttons { Button("閉じる", action: close).keyboardShortcut(.defaultAction) }
        case .failed(let reason):
            header("確かめられませんでした", systemImage: "exclamationmark.triangle.fill", color: .orange)
            Text(reason).textSelection(.enabled)
            buttons {
                Button("閉じる", action: close)
                Button("もう一度確かめる") { updater.check() }.keyboardShortcut(.defaultAction)
            }
        case .available(let release):
            found(release)
            if release.dmg == nil {
                Label("この Mac の CPU（\(AppUpdate.architecture)）向けの dmg は配っていません。ソースからビルドしてください。", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                placementNote
            }
            buttons(leading: true) {
                Button("リリースのページを開く") { NSWorkspace.shared.open(release.page) }
                Spacer()
                Button("閉じる", action: close)
                if updater.installBlocker == nil, release.dmg != nil {
                    Button("ダウンロード") { updater.downloadAndStage(release) }.keyboardShortcut(.defaultAction)
                }
            }
        case .downloading(let release, let fraction):
            found(release)
            ProgressView(value: fraction) {
                Text("ダウンロードしています（\(ByteCountFormatter.string(fromByteCount: release.dmg?.size ?? 0, countStyle: .file))）…")
            }
            buttons { Button("中止") { updater.cancel() } }
        case .verifying(let release):
            found(release)
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("署名と公証を確かめ、新しい Kagitaba を用意しています…")
            }
            buttons { Button("中止") { updater.cancel() } }
        case .ready(let release):
            found(release)
            Label("SHA-256、Developer ID の署名、Apple の公証を確かめました。", systemImage: "checkmark.seal.fill")
                .foregroundStyle(.green)
            Text("「インストールして再起動」を押すと、Kagitaba を終了してから入れ替え、新しい Kagitaba を起動します。保管庫はロックします。古い Kagitaba はゴミ箱に移します。")
                .font(.callout).foregroundStyle(.secondary)
            if let notice = updater.notice {
                Label(notice, systemImage: "info.circle").font(.callout).foregroundStyle(.orange)
            }
            buttons(leading: true) {
                Button("中止") { updater.cancel() }
                Spacer()
                Button("インストールして再起動") { updater.installAndRelaunch() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func found(_ release: AppUpdate.Release) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            header("新しいバージョンがあります", systemImage: "arrow.down.circle.fill", color: .accentColor)
            Text("お使いのバージョン \(updater.currentVersion) → 公開中のバージョン \(release.version.description)")
            ScrollView {
                Text(Self.notes(release.notes))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(10)
            }
            .frame(height: 240)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    /// このアプリが自分を入れ替えられない理由。
    @ViewBuilder private var placementNote: some View {
        if let reason = updater.installBlocker {
            Label(reason, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
        }
    }

    private func header(_ title: String, systemImage: String, color: Color) -> some View {
        Label(title, systemImage: systemImage).font(.headline).foregroundStyle(color)
    }

    /// ボタンは右に寄せる。leading のときは、content の中の Spacer より前のボタンが左に来る。
    private func buttons(leading: Bool = false, @ViewBuilder _ content: () -> some View) -> some View {
        HStack {
            if !leading { Spacer() }
            content()
        }
    }

    /// リリースの説明（GitHub の Markdown）。行は保ち、見出しは太字にし、行の中の書式だけを解釈する。
    /// リンクは開けないようにする（リリースの説明は GitHub の側にあり、確かめていない）。
    static func notes(_ markdown: String) -> AttributedString {
        let text = markdown.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let trimmed = line.drop { $0 == "#" }
            return trimmed.count < line.count ? "**\(trimmed.trimmingCharacters(in: .whitespaces))**" : String(line)
        }.joined(separator: "\n")
        var result = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(markdown)
        for run in result.runs where run.link != nil { result[run.range].link = nil }
        return result
    }
}
