import CryptoKit
import Darwin
import Foundation
import Security

/// 「アップデートを確認…」の部品。利用者が選んだときだけ、GitHub で公開中の最新のリリースを読み、
/// 頼まれたら dmg を落として確かめ（サイズ、SHA-256、dmg の Developer ID の署名と公証、アプリの署名と識別子とバージョン）、
/// 入れてあるアプリの隣に置く。入れ替えは終了が決まったときに行う。起動時や一定の間隔では確かめない。
enum AppUpdate {
    static let repository = "izawa/Kagitaba"
    static let latestURL = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    /// URLSession の既定の User-Agent はアプリの名前とビルド番号を含むので、固定の値を送る。
    static let userAgent = "Kagitaba-update-check"
    /// 入れてあるアプリの隣に置く、新しいアプリの名前の頭。
    static let stagingPrefix = ".Kagitaba-update-"
    /// 一回の確認で読む応答の上限。リリースの JSON はふつう数十キロバイトに収まる。
    static let responseLimit = 1 << 20
    /// 受け付ける dmg の大きさの上限。今の dmg は 6 MB ほど。
    static let dmgLimit: Int64 = 200 << 20
    /// この Mac の CPU。配布する dmg の名前に付く。
    static var architecture: String {
        #if arch(arm64)
        "arm64"
        #else
        "x86_64"
        #endif
    }

    struct Failure: Error, LocalizedError, Equatable {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    // MARK: バージョンとリリース

    /// major.minor.patch。数として比べる（0.10.0 > 0.9.12）。それ以外の形はバージョンとして扱わない。
    struct Version: Comparable, CustomStringConvertible, Sendable {
        let parts: [Int]
        init?(_ text: String) {
            let trimmed = text.hasPrefix("v") ? String(text.dropFirst()) : text
            let pieces = trimmed.split(separator: ".", omittingEmptySubsequences: false)
            guard pieces.count == 3 else { return nil }
            var parts: [Int] = []
            for piece in pieces {
                guard !piece.isEmpty, piece.count <= 9, piece.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(piece) else { return nil }
                parts.append(n)
            }
            self.parts = parts
        }
        static func < (a: Version, b: Version) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
        var description: String { parts.map(String.init).joined(separator: ".") }
    }

    struct Release: Sendable, Equatable {
        let version: Version
        let notes: String
        let page: URL
        /// この Mac の CPU 向けの dmg。配っていなければ nil（確かめた結果とリリースのページだけを出す）。
        let dmg: Asset?

        struct Asset: Sendable, Equatable {
            let name: String
            let url: URL
            let size: Int64
            /// 小文字の16進。
            let sha256: String
        }

        static func == (a: Release, b: Release) -> Bool { a.version == b.version && a.dmg == b.dmg }
    }

    /// GitHub の releases/latest の JSON から読む。この Mac の CPU の `Kagitaba-<バージョン>-<CPU>.dmg` がなければ、dmg は nil にする。
    /// dmg があるのに、配布元や大きさや SHA-256 の digest が想定外なら、リリース全体を読まない。
    static func release(fromJSON data: Data, architecture: String = architecture) throws -> Release {
        struct Raw: Decodable {
            let tag_name: String
            let body: String?
            let assets: [RawAsset]
        }
        struct RawAsset: Decodable {
            let name: String
            let size: Int64
            let browser_download_url: String
            let digest: String?
        }
        let raw: Raw
        do { raw = try JSONDecoder().decode(Raw.self, from: data) } catch { throw Failure("GitHub の応答を読めませんでした。") }
        guard let version = Version(raw.tag_name) else { throw Failure("最新のリリースのタグが想定外の形です（\(raw.tag_name)）。") }
        let name = "Kagitaba-\(version)-\(architecture).dmg"
        // ページはタグからではなく、確かめたバージョンから組み立てる。
        let page = URL(string: "https://github.com/\(repository)/releases/tag/v\(version)")!
        guard let asset = raw.assets.first(where: { $0.name == name }) else {
            return Release(version: version, notes: raw.body ?? "", page: page, dmg: nil)
        }
        guard let url = URL(string: asset.browser_download_url), isGitHub(url), asset.size > 0, asset.size <= dmgLimit else {
            throw Failure("最新のリリースの \(name) の配布元か大きさが想定外です。")
        }
        guard let digest = asset.digest, digest.hasPrefix("sha256:") else { throw Failure("GitHub に \(name) の SHA-256 がありません。") }
        let hex = String(digest.dropFirst("sha256:".count)).lowercased()
        guard hex.count == 64, hex.allSatisfy(\.isHexDigit) else { throw Failure("\(name) の SHA-256 が想定外の形です。") }
        return Release(version: version, notes: raw.body ?? "", page: page, dmg: .init(name: name, url: url, size: asset.size, sha256: hex))
    }

    /// GitHub の HTTPS の配布元（dmg は github.com から objects.githubusercontent.com などへ転送される）。
    static func isGitHub(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host()?.lowercased(), url.user == nil, url.password == nil else { return false }
        return host == "github.com" || host.hasSuffix(".githubusercontent.com")
    }

    /// Cookie、資格情報、キャッシュを使わず、固定の User-Agent を送るセッション。
    /// API の問い合わせでは転送に従わず、dmg では GitHub の配布元への転送だけに従う。
    static func session(followingGitHubRedirects: Bool) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["User-Agent": userAgent, "Accept": "application/vnd.github+json"]
        config.timeoutIntervalForRequest = 30
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config, delegate: RedirectPolicy(followGitHub: followingGitHubRedirects), delegateQueue: nil)
    }

    /// 最新のリリース。試験では feed と session を差し替える（アプリには差し替える口を設けない）。
    static func latest(feed: URL = latestURL, session given: URLSession? = nil) async throws -> Release {
        let session = given ?? session(followingGitHubRedirects: false)
        defer { if given == nil { session.finishTasksAndInvalidate() } }
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do { (bytes, response) = try await session.bytes(from: feed) } catch {
            throw Failure("GitHub に接続できませんでした（\(error.localizedDescription)）。")
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            if http.statusCode == 403 || http.statusCode == 429 { throw Failure("GitHub の問い合わせの上限に達しました。時間をおいてから確かめてください。") }
            throw Failure("GitHub が \(http.statusCode) を返しました。")
        }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                guard data.count <= responseLimit else { throw Failure("GitHub の応答が大きすぎます。") }
            }
        } catch let failure as Failure { throw failure } catch {
            throw Failure("GitHub の応答を最後まで読めませんでした（\(error.localizedDescription)）。")
        }
        return try release(fromJSON: data)
    }

    // MARK: ダウンロード

    /// 落とした dmg が、リリースのサイズと SHA-256 に一致するか。
    static func verifyDownload(_ file: URL, against asset: Release.Asset) throws {
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? -1
        guard size == asset.size else { throw Failure("落としたファイルが \(size) バイトで、公開されている \(asset.size) バイトと違います。") }
        guard let handle = try? FileHandle(forReadingFrom: file) else { throw Failure("落としたファイルを読めません。") }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard hex == asset.sha256 else { throw Failure("落としたファイルの SHA-256 が、公開されているものと違います。") }
    }

    // MARK: 署名

    /// 開発者の Team ID。本体とホストの確認（PeerSignature）と同じものに固定する。
    static let team = "FJYY683YHH"
    static let bundleIdentifier = "org.izawa.Kagitaba"
    /// Developer ID Application の署名（Apple の根、Developer ID の中間証明書と末端証明書の印、Team ID）。
    static let developerID = #"anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "\#(team)""#

    /// 動いているアプリが、Developer ID で署名した Kagitaba か（アドホック署名のローカルのビルドは入れ替えない）。
    static func runningIsDeveloperID() -> Bool {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return false }
        return (try? check(code: staticCode, requirement: PeerSignature.app, flags: [])) != nil
    }

    /// dmg が Team ID の Developer ID で署名され、公証の票が付いているか。署名は dmg 全体を覆うので、中のアプリも公証されたものになる。
    static func verifyDMG(_ dmg: URL) throws {
        try check(dmg, requirement: developerID + " and notarized", flags: [], what: "dmg")
    }

    /// dmg の中の（または隣に置いた）アプリが、Team ID の Developer ID で署名された Kagitaba で、入れ子の署名もすべて有効で、
    /// Chrome の中継役も Kagitaba のものとして署名され、バージョンが expected で、この macOS で動くか。
    static func verifyApp(_ app: URL, expected: Version) throws {
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        try check(app, requirement: PeerSignature.app, flags: flags, what: "新しいアプリ")
        try check(app.appendingPathComponent("Contents/Helpers/kagitaba-chrome-host"), requirement: PeerSignature.host,
                  flags: SecCSFlags(rawValue: kSecCSStrictValidate), what: "新しいアプリの Chrome の中継役")
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == bundleIdentifier else { throw Failure("新しいアプリが Kagitaba ではありません。") }
        guard let text = info?["CFBundleShortVersionString"] as? String, Version(text) == expected else {
            throw Failure("新しいアプリのバージョンが \(expected) ではありません。")
        }
        let cpu = architecture == "arm64" ? NSBundleExecutableArchitectureARM64 : NSBundleExecutableArchitectureX86_64
        guard Bundle(url: app)?.executableArchitectures?.contains(NSNumber(value: cpu)) == true else {
            throw Failure("新しいアプリに、この Mac の CPU（\(architecture)）向けの実行形式がありません。")
        }
        if let minimum = info?["LSMinimumSystemVersion"] as? String {
            let numbers = minimum.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            guard (1...3).contains(numbers.count), !numbers.contains(nil) else { throw Failure("新しいアプリが求める macOS のバージョンを読めません（\(minimum)）。") }
            let parts = numbers.compactMap { $0 } + [0, 0]
            guard ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: parts[0], minorVersion: parts[1], patchVersion: parts[2])) else {
                throw Failure("新しいアプリには macOS \(minimum) 以降が要ります。")
            }
        }
    }

    /// アプリの署名の cdhash。確かめたアプリと、入れ替える直前のアプリが同じものかを見分ける。
    static func cdhash(_ app: URL) -> Data? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, [], &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
    }

    private static func check(_ url: URL, requirement: String, flags: SecCSFlags, what: String) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { throw Failure("\(what)に署名がありません。") }
        do { try check(code: code, requirement: requirement, flags: flags) } catch let error as Failure {
            throw Failure("\(what)の署名を確かめられません（\(error.message)）。")
        }
    }

    private static func check(code: SecStaticCode, requirement text: String, flags: SecCSFlags) throws {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else { throw Failure("署名の要件を作れません") }
        var error: Unmanaged<CFError>?
        let status = SecStaticCodeCheckValidityWithErrors(code, flags, requirement, &error)
        guard status == errSecSuccess else {
            throw Failure(error?.takeRetainedValue().localizedDescription ?? (SecCopyErrorMessageString(status, nil) as String? ?? "\(status)"))
        }
    }

    // MARK: 入れる場所

    /// その場で入れ替えられない理由。
    enum Placement: Equatable {
        /// /Applications と ~/Applications のどちらにもない（実際のパスで判断するので、隔離された場所で動くものも含む）。
        case notInApplications
        /// 「アプリケーション」フォルダにあるが、フォルダかアプリに書き込めない。
        case notWritable(folder: String)
    }

    /// bundle のアプリをその場で入れ替えられない理由。入れ替えられるなら nil。
    static func installBlocker(bundle: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Placement? {
        let real = bundle.resolvingSymlinksInPath().standardizedFileURL
        let parent = real.deletingLastPathComponent().path
        let allowed = ["/Applications", home.appendingPathComponent("Applications").resolvingSymlinksInPath().standardizedFileURL.path]
        guard allowed.contains(parent), real.pathExtension == "app" else { return .notInApplications }
        guard FileManager.default.isWritableFile(atPath: parent), FileManager.default.isWritableFile(atPath: real.path) else {
            return .notWritable(folder: parent)
        }
        return nil
    }

    // MARK: dmg と、隣に置くアプリ

    /// dmg を、workDir の中の新しいフォルダに読み取り専用でつなぐ。つないだ場所を返す。
    static func mount(_ dmg: URL, in workDir: URL) throws -> URL {
        let point = workDir.appendingPathComponent("mount-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: point, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", point.path, dmg.path])
        return point
    }

    /// 外して、空になったフォルダを消す（rmdir はつないだ中身に触れない）。
    static func detach(_ point: URL) {
        if (try? run("/usr/bin/hdiutil", ["detach", point.path])) == nil { _ = try? run("/usr/bin/hdiutil", ["detach", "-force", point.path]) }
        rmdir(point.path)
    }

    /// つないだ dmg の一番上の Kagitaba.app（リンクではない本物のフォルダ）。
    static func appInDMG(_ point: URL) throws -> URL {
        let app = point.appendingPathComponent("Kagitaba.app", isDirectory: true)
        let values = try? app.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard values?.isDirectory == true, values?.isSymbolicLink != true else { throw Failure("dmg に Kagitaba.app がありません。") }
        return app
    }

    /// app を installed の隣に写す（同じボリュームなので、入れ替えは一回の rename で済む）。
    static func stage(_ app: URL, beside installed: URL) throws -> URL {
        let staged = installed.deletingLastPathComponent()
            .appendingPathComponent("\(stagingPrefix)\(getpid())-\(UUID().uuidString).app", isDirectory: true)
        do { try run("/usr/bin/ditto", [app.path, staged.path]) } catch {
            try? FileManager.default.removeItem(at: staged)
            throw Failure("新しいアプリを、入れてあるアプリの隣に写せませんでした（\(error.localizedDescription)）。")
        }
        return staged
    }

    /// staged と installed を一回の rename で入れ替える。成功すると、古いアプリが staged の場所に来る。
    static func swap(_ staged: URL, with installed: URL) throws {
        guard renamex_np(staged.path, installed.path, UInt32(RENAME_SWAP)) == 0 else {
            throw Failure("アプリを入れ替えられませんでした（\(String(cString: strerror(errno)))）。")
        }
    }

    /// 終わった Kagitaba（異常終了や、入れずに終了したもの）が installed の隣に残した新しいアプリ。
    /// 名前に置いたプロセスの ID があり、動いているプロセスのものは残す。
    static func removeStaged(beside installed: URL, isAlive: (pid_t) -> Bool = isAlive) {
        removeAbandoned(in: installed.deletingLastPathComponent(), prefix: stagingPrefix, suffix: ".app", isAlive: isAlive) {
            try? FileManager.default.removeItem(at: $0)
        }
    }

    static let workPrefix = "Kagitaba-update-"

    /// 一回のダウンロード（dmg と、それをつなぐ場所）のための新しいフォルダ。
    static func newWorkDir(in parent: URL = FileManager.default.temporaryDirectory) -> URL {
        parent.appendingPathComponent("\(workPrefix)\(getpid())-\(UUID().uuidString)", isDirectory: true)
    }

    /// 途中で終わった Kagitaba が残したダウンロードのフォルダ（つないだままの dmg も外す）。
    static func removeAbandonedWork(in parent: URL = FileManager.default.temporaryDirectory, isAlive: (pid_t) -> Bool = isAlive) {
        removeAbandoned(in: parent, prefix: workPrefix, suffix: "", isAlive: isAlive, remove: cleanUp(workDir:))
    }

    static func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    /// `<prefix><pid>-<UUID><suffix>` の名前で、そのプロセスが終わっているものを消す（このプロセスは動いている扱い）。
    /// 頭が同じでも形の違うものと、リンクは消さない。
    private static func removeAbandoned(in parent: URL, prefix: String, suffix: String, isAlive: (pid_t) -> Bool, remove: (URL) -> Void) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(suffix) {
            let core = name.dropFirst(prefix.count).dropLast(suffix.count)
            guard let dash = core.firstIndex(of: "-"), let owner = pid_t(core[..<dash]), owner > 0,
                  UUID(uuidString: String(core[core.index(after: dash)...])) != nil else { continue }
            let url = parent.appendingPathComponent(name)
            guard !isAlive(owner), !isLink(url) else { continue }
            remove(url)
        }
    }

    private static func isLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    /// ファイルの同一性（デバイスと inode）。パスが同じものを指しているかを見分ける。
    static func fileID(_ url: URL) -> [Int]? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              let dev = a[.systemNumber] as? Int, let ino = a[.systemFileNumber] as? Int else { return nil }
        return [dev, ino]
    }

    /// workDir に残ったつないだ dmg を外し、フォルダを消す。
    static func cleanUp(workDir: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: workDir.path)) ?? []
        for name in names where name.hasPrefix("mount-") && !isLink(workDir.appendingPathComponent(name)) {
            detach(workDir.appendingPathComponent(name))
        }
        try? FileManager.default.removeItem(at: workDir)
    }

    @discardableResult
    private static func run(_ tool: String, _ arguments: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard p.terminationStatus == 0 else {
            throw Failure("\((tool as NSString).lastPathComponent) が失敗しました：\(text.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return text
    }
}

/// 転送の扱い。API の問い合わせでは従わず（3xx をそのまま失敗にする）、dmg では GitHub の配布元への転送だけに従う。
private final class RedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    let followGitHub: Bool
    init(followGitHub: Bool) { self.followGitHub = followGitHub }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard followGitHub, let url = request.url, AppUpdate.isGitHub(url) else { return nil }
        return request
    }
}
