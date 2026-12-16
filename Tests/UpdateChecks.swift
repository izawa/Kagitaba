import Foundation
import CryptoKit
import Darwin

/// 「アップデートを確認…」の部品の試験。GitHub には接続せず、手元のファイルと偽の応答で確かめる。
extension RoundTrip {
    static func checkAppUpdate(in root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        typealias V = AppUpdate.Version
        // バージョンは数として比べ、ほかの形はバージョンとして扱わない。
        require(V("0.10.0")! > V("0.9.12")! && V("v1.0.0")! == V("1.0.0")! && V("0.7.1")! < V("0.8.0")!, "バージョンの比較")
        for bad in ["0.7", "0.7.1.2", "0.7.x", "0..1", " 0.7.1", "０.7.1", "0.7.-1", "v", "1234567890.0.0"] {
            require(V(bad) == nil, "バージョンではない形：\(bad)")
        }

        // 「利用マニュアル…」：配布したビルドはそのバージョンのタグの入口を、ほかは main の入口を指す。
        typealias G = AssistantGuide
        require(G.ref(version: "0.8.5", released: true) == "v0.8.5" && G.ref(version: "0.8.2", released: true) == "v0.8.2", "配布したビルドはタグの入口")
        for (version, released) in [("0.8.5", false), ("0.8.1", true), ("0.8", true), ("?", true)] {
            require(G.ref(version: version, released: released) == "main", "main の入口：\(version) \(released)")
        }
        require(G.entryURL(version: "0.8.5", released: true).absoluteString == "https://raw.githubusercontent.com/izawa/Kagitaba/v0.8.5/ASSISTANTS.md", "入口の URL")
        require(G.prompt(version: "0.8.5", commit: "abc1234", released: true) == "Kagitaba 0.8.5 を使っています。\nhttps://raw.githubusercontent.com/izawa/Kagitaba/v0.8.5/ASSISTANTS.md を読んで、その指示に従って答えてください。\n\nしたいこと：", "配布したビルドの文面")
        require(G.prompt(version: "0.8.5", commit: "abc1234+", released: false) == "自分でビルドした Kagitaba（バージョン 0.8.5、コミット abc1234+）を使っています。\nhttps://raw.githubusercontent.com/izawa/Kagitaba/main/ASSISTANTS.md を読んで、その指示に従って答えてください。\n\nしたいこと：", "自分でビルドしたものの文面")

        let digest = String(repeating: "ab", count: 32)
        func json(tag: String = "v0.8.0", name: String = "Kagitaba-0.8.0-arm64.dmg",
                  url: String = "https://github.com/izawa/Kagitaba/releases/download/v0.8.0/Kagitaba-0.8.0-arm64.dmg",
                  digest: String? = "sha256:" + digest) -> Data {
            var asset: [String: Any] = ["name": name, "size": 1234, "browser_download_url": url]
            if let digest { asset["digest"] = digest }
            return try! JSONSerialization.data(withJSONObject: ["tag_name": tag, "body": "## 変わったこと\n- 試験", "assets": [asset]])
        }
        let release = try AppUpdate.release(fromJSON: json(), architecture: "arm64")
        require(release.version == V("0.8.0")! && release.dmg?.size == 1234 && release.dmg?.sha256 == digest
                && release.page.absoluteString == "https://github.com/izawa/Kagitaba/releases/tag/v0.8.0", "リリースを読む")
        func fails(_ data: Data, _ reason: String) {
            require((try? AppUpdate.release(fromJSON: data, architecture: "arm64")) == nil, reason)
        }
        let other = try AppUpdate.release(fromJSON: json(name: "Kagitaba-0.8.0-x86_64.dmg"), architecture: "arm64")
        require(other.version == V("0.8.0")! && other.dmg == nil, "ほかの CPU の dmg だけなら、バージョンだけを読む")
        require(try AppUpdate.release(fromJSON: json(name: "Kagitaba-0.7.9-arm64.dmg"), architecture: "arm64").dmg == nil, "タグと違うバージョンの dmg は使わない")
        fails(json(digest: nil), "SHA-256 のない dmg は読まない")
        fails(json(digest: "sha1:" + digest), "SHA-256 でない digest は読まない")
        fails(json(digest: "sha256:abc"), "長さの違う digest は読まない")
        fails(json(url: "http://github.com/x.dmg"), "HTTPS でない配布元は読まない")
        fails(json(url: "https://github.com.example.com/x.dmg"), "GitHub に似たほかのホストは読まない")
        fails(json(url: "https://user@github.com/x.dmg"), "利用者名の付いた URL は読まない")
        fails(json(tag: "latest"), "バージョンでないタグは読まない")
        fails(try! JSONSerialization.data(withJSONObject: ["tag_name": "v0.8.0", "assets": [["name": "Kagitaba-0.8.0-arm64.dmg", "size": AppUpdate.dmgLimit + 1,
              "browser_download_url": "https://github.com/x.dmg", "digest": "sha256:" + digest]]]), "大きすぎる dmg は読まない")
        fails(Data("not json".utf8), "JSON でない応答は読まない")
        require(AppUpdate.isGitHub(URL(string: "https://objects.githubusercontent.com/a")!)
                && AppUpdate.isGitHub(URL(string: "https://release-assets.githubusercontent.com/a")!)
                && !AppUpdate.isGitHub(URL(string: "https://githubusercontent.com.evil.example/a")!)
                && !AppUpdate.isGitHub(URL(string: "file:///tmp/a.dmg")!), "GitHub の配布元の判定")

        // 応答の読み込み：手元のファイルを偽の応答にする。大きすぎる応答は途中でやめる。
        let feed = root.appendingPathComponent("release.json")
        try json(name: "Kagitaba-0.8.0-\(AppUpdate.architecture).dmg").write(to: feed)
        let local = URLSession(configuration: .ephemeral)
        require(try await AppUpdate.latest(feed: feed, session: local).version == V("0.8.0")!, "応答からリリースを読む")
        let huge = root.appendingPathComponent("huge.json")
        try Data(repeating: 0x20, count: AppUpdate.responseLimit + 1).write(to: huge)
        do {
            _ = try await AppUpdate.latest(feed: huge, session: local)
            require(false, "大きすぎる応答を読んだ")
        } catch let failure as AppUpdate.Failure {
            require(failure.message.contains("大きすぎ"), "大きすぎる応答の理由：\(failure.message)")
        }

        // ダウンロードの照合：サイズと SHA-256 の両方が合うときだけ通す。
        let dmg = root.appendingPathComponent("download.dmg")
        let body = Data("架空の dmg".utf8)
        try body.write(to: dmg)
        let hex = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        let url = URL(string: "https://github.com/x.dmg")!
        try AppUpdate.verifyDownload(dmg, against: .init(name: "x", url: url, size: Int64(body.count), sha256: hex))
        require((try? AppUpdate.verifyDownload(dmg, against: .init(name: "x", url: url, size: Int64(body.count) + 1, sha256: hex))) == nil, "サイズの違い")
        require((try? AppUpdate.verifyDownload(dmg, against: .init(name: "x", url: url, size: Int64(body.count), sha256: digest))) == nil, "SHA-256 の違い")
        // 署名のないファイルは、dmg としてもアプリとしても通さない。
        require((try? AppUpdate.verifyDMG(dmg)) == nil, "署名のない dmg")
        require((try? AppUpdate.verifyApp(root, expected: V("0.8.0")!)) == nil, "署名のないアプリ")
        require(AppUpdate.cdhash(dmg) == nil, "署名のないファイルには cdhash がない")

        // 入れ替えられる場所：「アプリケーション」フォルダの .app だけ。
        let home = root.appendingPathComponent("home", isDirectory: true)
        let apps = home.appendingPathComponent("Applications", isDirectory: true)
        let app = apps.appendingPathComponent("Kagitaba.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        require(AppUpdate.installBlocker(bundle: app, home: home) == nil, "~/Applications のアプリは入れ替えられる")
        require(AppUpdate.installBlocker(bundle: root.appendingPathComponent("Kagitaba.app"), home: home) == .notInApplications, "ほかの場所のアプリ")
        let link = root.appendingPathComponent("link.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: app)
        require(AppUpdate.installBlocker(bundle: link, home: home) == nil, "リンクは実際の場所で判断する")

        // 入れ替え：一回の rename で入れ替わり、古いものが隣に来る。
        let staged = apps.appendingPathComponent("\(AppUpdate.stagingPrefix)1-\(UUID().uuidString).app", isDirectory: true)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        try Data("new".utf8).write(to: staged.appendingPathComponent("mark"))
        try Data("old".utf8).write(to: app.appendingPathComponent("mark"))
        try AppUpdate.swap(staged, with: app)
        require((try? String(contentsOf: app.appendingPathComponent("mark"), encoding: .utf8)) == "new"
                && (try? String(contentsOf: staged.appendingPathComponent("mark"), encoding: .utf8)) == "old", "入れ替え")

        // 残りものの掃除：終わったプロセスの、形の合うものだけを消す。
        let alive = apps.appendingPathComponent("\(AppUpdate.stagingPrefix)2-\(UUID().uuidString).app", isDirectory: true)
        let odd = apps.appendingPathComponent("\(AppUpdate.stagingPrefix)notapid.app", isDirectory: true)
        for folder in [alive, odd] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        AppUpdate.removeStaged(beside: app) { $0 == 2 }
        let fm = FileManager.default
        require(!fm.fileExists(atPath: staged.path) && fm.fileExists(atPath: alive.path) && fm.fileExists(atPath: odd.path)
                && fm.fileExists(atPath: app.path), "隣に置いたものの掃除")
        let work = root.appendingPathComponent("tmp", isDirectory: true)
        let abandoned = AppUpdate.newWorkDir(in: work)
        try fm.createDirectory(at: abandoned, withIntermediateDirectories: true)
        AppUpdate.removeAbandonedWork(in: work) { _ in true }
        require(fm.fileExists(atPath: abandoned.path), "このプロセスのダウンロードのフォルダは残す")
        AppUpdate.removeAbandonedWork(in: work) { _ in false }
        require(!fm.fileExists(atPath: abandoned.path), "終わったプロセスのダウンロードのフォルダは消す")
        print("アップデートの確認の、バージョンの比較、リリースの読み込み、ダウンロードの照合、入れ替えと掃除を確認しました。")
    }
}
