import AppKit
import Foundation
import os

/// 「アップデートを確認…」の進行。利用者が選んだときだけ動く。最新のリリースを確かめ、頼まれたら落として確かめ、
/// 入れてあるアプリの隣に置く。入れ替えは、終了してよいと決まったとき（applicationShouldTerminate で
/// 未保存の変更などの確認を通ったあと）に行い、失敗したら終了を取りやめる。新しいアプリはこのプロセスが終わってから開く。
@MainActor
final class UpdateController: ObservableObject {
    enum Phase: Equatable {
        case idle
        case checking
        case upToDate(String)
        case localNewer(current: String, latest: String)
        case available(AppUpdate.Release)
        case downloading(AppUpdate.Release, fraction: Double)
        case verifying(AppUpdate.Release)
        case ready(AppUpdate.Release)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    /// 入れ替えのために終了しようとして、取りやめになったときの説明。
    @Published private(set) var notice: String?
    private var task: Task<Void, Never>?
    /// 今の試み。取り消した試みは、phase にも staged にも触れずに終わる。
    private var attempt = UUID()
    /// 隣に置いたアプリと、確かめたときのバージョン。終了時にもう一度確かめてから入れ替える。
    private var staged: URL?
    private var stagedVersion: AppUpdate.Version?
    /// dmg の中で確かめたアプリの cdhash。隣に置いたものと、入れ替える直前のものがこれと同じかを確かめる。
    private var stagedHash: Data?
    /// 入れ替えたあとの古いアプリ。終了するときにゴミ箱に移す。
    private var replaced: URL?
    /// 利用者が「インストールして再起動」を選んで、終了しようとしているあいだ。
    private(set) var installRequested = false

    var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }
    /// 入れてあるアプリの実際の場所。リンクを通して起動していても、入れ替えるのはリンクの先のアプリにする。
    var installed: URL { Bundle.main.bundleURL.resolvingSymlinksInPath() }

    /// 動いているアプリが Developer ID で署名されているか（動いているあいだは変わらないので、一度だけ読む）。
    private static let signed = AppUpdate.runningIsDeveloperID()
    /// 起動したときのアプリ。入れ替えるのはこれだけで、そのあいだにほかの方法で入れたものには触れない。
    private static let launchedBundle = AppUpdate.fileID(Bundle.main.bundleURL.resolvingSymlinksInPath())

    /// このアプリが自分を入れ替えられない理由（確かめることと、リリースのページを開くことはできる）。
    var installBlocker: String? {
        guard Self.signed else { return "このビルドは Developer ID で署名されていないので、自分では入れ替えられません。" }
        switch AppUpdate.installBlocker(bundle: installed) {
        case nil: return nil
        case .notInApplications: return "「アプリケーション」フォルダにある Kagitaba だけが、自分を入れ替えられます。"
        case .notWritable(let folder): return "「\(folder)」に書き込む権限がないので、自分では入れ替えられません。管理者のアカウントで入れ替えてください。"
        }
    }

    // MARK: 確認

    func check() {
        switch phase {
        case .checking, .downloading, .verifying, .ready: return   // 進行中
        default: break
        }
        notice = nil
        phase = .checking
        task = Task {
            do {
                let release = try await AppUpdate.latest()
                guard let current = AppUpdate.Version(currentVersion) else {
                    phase = .failed("このアプリのバージョン（\(currentVersion)）を読めません。")
                    return
                }
                if release.version > current { phase = .available(release) }
                else if release.version == current { phase = .upToDate(currentVersion) }
                else { phase = .localNewer(current: currentVersion, latest: release.version.description) }
            } catch {
                phase = .failed(Self.reason("GitHub で公開中のバージョンを確かめられませんでした。", error))
            }
        }
    }

    private static func reason(_ stage: String, _ error: Error) -> String { "\(stage)\n\(error.localizedDescription)" }

    // MARK: ダウンロード、確認、隣に置く

    func downloadAndStage(_ release: AppUpdate.Release) {
        guard installBlocker == nil, let asset = release.dmg else { return }
        let id = UUID()
        attempt = id
        notice = nil
        phase = .downloading(release, fraction: 0)
        let work = AppUpdate.newWorkDir()
        let installed = self.installed
        task = Task {
            // どの試みも、自分のフォルダ（dmg、つないだ場所）を消す。hdiutil の終了を待つので、メインのスレッドでは実行しない。
            // 終わる前にアプリを終了したときは、次の起動時の removeAbandonedWork が消す。
            defer { Task.detached(priority: .utility) { AppUpdate.cleanUp(workDir: work) } }
            do {
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let dmg = work.appendingPathComponent(asset.name)
                do { try await fetch(release, asset, to: dmg, attempt: id) } catch {
                    throw Stage(message: "dmg を落とせませんでした。", underlying: error)
                }
                guard attempt == id else { throw CancellationError() }
                phase = .verifying(release)
                // 確かめるあいだはメインのスレッドを止めない。取り消すと、次の段（つなぐ前、写す前）で止まる。
                let worker = Task.detached { () throws -> (URL, Data) in
                    do {
                        try AppUpdate.verifyDownload(dmg, against: asset)
                        try AppUpdate.verifyDMG(dmg)
                    } catch { throw Stage(message: "落とした dmg が公開されたものと一致しないか、署名と公証を確かめられません。", underlying: error) }
                    try Task.checkCancellation()
                    let point: URL, app: URL
                    do { point = try AppUpdate.mount(dmg, in: work) } catch {
                        throw Stage(message: "落とした dmg を開けませんでした。", underlying: error)
                    }
                    defer { AppUpdate.detach(point) }
                    do { app = try AppUpdate.appInDMG(point) } catch {
                        throw Stage(message: "dmg の中に Kagitaba が見つかりません。", underlying: error)
                    }
                    let hash: Data
                    do {
                        try AppUpdate.verifyApp(app, expected: release.version)
                        guard let h = AppUpdate.cdhash(app) else { throw AppUpdate.Failure("署名の cdhash を読めません。") }
                        hash = h
                    } catch {
                        throw Stage(message: "dmg の中の Kagitaba の署名かバージョンを確かめられません。", underlying: error)
                    }
                    try Task.checkCancellation()
                    let staged: URL
                    do { staged = try AppUpdate.stage(app, beside: installed) } catch {
                        throw Stage(message: "新しい Kagitaba を「アプリケーション」フォルダに用意できませんでした。", underlying: error)
                    }
                    do {
                        try AppUpdate.verifyApp(staged, expected: release.version)
                        guard AppUpdate.cdhash(staged) == hash else { throw AppUpdate.Failure("写したアプリが dmg の中のものと違います。") }
                    } catch {
                        try? FileManager.default.removeItem(at: staged)
                        throw Stage(message: "新しい Kagitaba を「アプリケーション」フォルダに用意できませんでした。", underlying: error)
                    }
                    return (staged, hash)
                }
                let (staged, hash) = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                // 確かめているあいだに取り消した試みは、写したものも消す。
                guard attempt == id else {
                    try? FileManager.default.removeItem(at: staged)
                    return
                }
                self.staged = staged
                stagedVersion = release.version
                stagedHash = hash
                phase = .ready(release)
            } catch {
                guard attempt == id else { return }
                if error is CancellationError || (error as? URLError)?.code == .cancelled
                    || ((error as? Stage)?.underlying as? URLError)?.code == .cancelled {
                    phase = .available(release)
                } else if let stage = error as? Stage {
                    phase = .failed(Self.reason(stage.message, stage.underlying))
                } else {
                    phase = .failed(error.localizedDescription)
                }
            }
        }
    }

    /// どの段で失敗したかを添えた失敗。
    private struct Stage: Error {
        let message: String
        let underlying: Error
    }

    private func fetch(_ release: AppUpdate.Release, _ asset: AppUpdate.Release.Asset, to file: URL, attempt id: UUID) async throws {
        let progress = DownloadProgress(limit: asset.size) { [weak self] fraction in
            Task { @MainActor in
                guard let self, self.attempt == id, case .downloading = self.phase else { return }
                self.phase = .downloading(release, fraction: fraction)
            }
        }
        let session = AppUpdate.session(followingGitHubRedirects: true)
        defer { session.finishTasksAndInvalidate() }
        try await withTaskCancellationHandler {
            let temp: URL, response: URLResponse
            do { (temp, response) = try await session.download(from: asset.url, delegate: progress) } catch {
                if progress.exceeded { throw AppUpdate.Failure("公開されている大きさ（\(asset.size) バイト）を超えて送られてきたので、止めました。") }
                throw error
            }
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                try? FileManager.default.removeItem(at: temp)
                throw AppUpdate.Failure("GitHub が \(http.statusCode) を返しました。")
            }
            try FileManager.default.moveItem(at: temp, to: file)
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    /// ダウンロードか確認を止めるか、隣に置いたアプリを捨てる。
    func cancel() {
        attempt = UUID()
        task?.cancel()
        task = nil
        if let staged { try? FileManager.default.removeItem(at: staged) }
        staged = nil
        stagedHash = nil
        notice = nil
        switch phase {
        case .downloading(let r, _), .verifying(let r), .ready(let r): phase = .available(r)
        default: break
        }
    }

    // MARK: 終了時の入れ替え

    /// 「インストールして再起動」。終了を始め、入れ替えは終了が決まったときに行う。
    func installAndRelaunch() {
        guard staged != nil else { return }
        notice = nil
        installRequested = true
        NSApp.terminate(nil)
        // ここに戻ったら、終了は取りやめになっている。
        installRequested = false
        if case .ready = phase, notice == nil {
            notice = "終了を取りやめたので、入れ替えていません。編集中の項目や保管庫の保存を済ませてから、もう一度選んでください。"
        }
    }

    /// applicationShouldTerminate から、ほかの確認がすべて通ったあとに呼ぶ。隣に置いたアプリと入れ替える。
    /// 入れ替えられなければ false を返し、終了を取りやめる（理由はウインドウに出す）。
    func swapForInstall() -> Bool {
        guard installRequested, let staged else { return true }
        do {
            // 確かめたあとで変えられていないか、入れ替える直前にもう一度確かめる。入れてあるアプリが、動いているものと同じかも確かめる。
            guard let stagedVersion, let stagedHash else { throw AppUpdate.Failure("隣に置いたアプリを確かめられません。") }
            try AppUpdate.verifyApp(staged, expected: stagedVersion)
            guard AppUpdate.cdhash(staged) == stagedHash else { throw AppUpdate.Failure("隣に置いたアプリが、確かめたあとで変わっています。") }
            let onDisk = NSDictionary(contentsOf: installed.appendingPathComponent("Contents/Info.plist"))
            guard let launched = Self.launchedBundle, AppUpdate.fileID(installed) == launched,
                  onDisk?["CFBundleShortVersionString"] as? String == currentVersion,
                  onDisk?["CFBundleVersion"] as? String == Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else {
                throw AppUpdate.Failure("Kagitaba を起動したあとで、入れてあるアプリが入れ替えられています。")
            }
            try AppUpdate.swap(staged, with: installed)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            self.staged = nil
            phase = .failed(Self.reason("Kagitaba を入れ替えられませんでした。今のバージョンのまま動いています。", error))
            return false
        }
        self.staged = nil
        replaced = staged   // ここにあるのは古いアプリ
        return true
    }

    /// applicationWillTerminate から呼ぶ。入れ替えたあとなら、古いアプリをゴミ箱に移し、このプロセスが終わってから新しいアプリを開く。
    /// 入れ替えていなければ、隣に置いたアプリとダウンロードのフォルダ（つないだ dmg も）を消す。
    func finishAtQuit() {
        // 落としているか確かめている途中なら、止めるだけにする。使っているフォルダや写しかけのアプリは、動いている処理と
        // 取り合わないよう、その試みの後片付けと、次に起動したときの掃除に任せる（名前にこのプロセスの ID がある）。
        task?.cancel()
        if let staged { try? FileManager.default.removeItem(at: staged) }
        guard let replaced else { return }
        // 新しいアプリを開く待ち合わせを先に始める（古いアプリをゴミ箱に移すのに失敗しても、新しいアプリは開く）。
        Self.relaunch(installed)
        // ゴミ箱で分かる名前にする（隣に置くときの名前は「.」で始まる）。ゴミ箱に移せなくても、次の起動で消されない名前で残す。
        let old = installed.deletingLastPathComponent().appendingPathComponent("Kagitaba (old \(currentVersion)).app")
        let named = (try? FileManager.default.moveItem(at: replaced, to: old)) != nil ? old : replaced
        try? FileManager.default.trashItem(at: named, resultingItemURL: nil)
    }

    /// このプロセスが終わってから app を開く（切り離したシェルで待つ）。1分で諦める。
    private static func relaunch(_ app: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", #"i=0; while kill -0 "$0" 2>/dev/null; do sleep 0.2; i=$((i+1)); [ $i -gt 300 ] && exit 0; done; exec /usr/bin/open "$1""#,
                       String(ProcessInfo.processInfo.processIdentifier), app.path]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    /// 起動時に、終わった Kagitaba が残したものを消す。
    func removeLeftovers() {
        _ = Self.launchedBundle
        // つないだ dmg を外すのを待つことがあるので、起動の流れから外す。
        Task.detached(priority: .utility) { AppUpdate.removeAbandonedWork() }
        guard AppUpdate.installBlocker(bundle: installed) == nil else { return }
        AppUpdate.removeStaged(beside: installed)
    }
}

/// ダウンロードの進み具合を伝える。公開されている大きさを超えて送られてきたら止める。
private final class DownloadProgress: NSObject, URLSessionDownloadDelegate, Sendable {
    let limit: Int64
    let report: @Sendable (Double) -> Void
    private let over = OSAllocatedUnfairLock(initialState: false)
    var exceeded: Bool { over.withLock { $0 } }
    init(limit: Int64, report: @escaping @Sendable (Double) -> Void) {
        self.limit = limit
        self.report = report
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten written: Int64, totalBytesExpectedToWrite expected: Int64) {
        guard written <= limit else {
            over.withLock { $0 = true }
            downloadTask.cancel()
            return
        }
        report(Double(written) / Double(limit))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}
