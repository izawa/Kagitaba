import Foundation
import Darwin

extension RoundTrip {
    /// 長さ付き JSON。上限を超える長さ、途中の EOF、何も送らずに閉じた場合を区別する。
    static func checkFrames() throws {
        func pipePair() -> (Int32, Int32) {
            var fds: [Int32] = [0, 0]
            require(pipe(&fds) == 0, "パイプ")
            return (fds[0], fds[1])
        }
        var (reader, writer) = pipePair()
        try Frames.write(writer, Data(#"{"v":1}"#.utf8))
        close(writer)
        require(try Frames.read(reader) == Data(#"{"v":1}"#.utf8), "一件を読む")
        require(try Frames.read(reader) == nil, "閉じたあとは nil")
        close(reader)

        (reader, writer) = pipePair()
        var huge = UInt32(Frames.limit + 1)
        _ = write(writer, &huge, 4)
        close(writer)
        do { _ = try Frames.read(reader); fatalError("上限を超える長さを受け入れた") } catch Frames.Failure.tooLong {}
        close(reader)

        (reader, writer) = pipePair()
        var length = UInt32(10)
        _ = write(writer, &length, 4)
        _ = write(writer, "abc", 3)
        close(writer)
        do { _ = try Frames.read(reader); fatalError("途中の EOF を受け入れた") } catch Frames.Failure.truncated {}
        close(reader)

        (reader, writer) = pipePair()
        _ = write(writer, "ab", 2)
        close(writer)
        do { _ = try Frames.read(reader); fatalError("長さの途中の EOF を受け入れた") } catch Frames.Failure.truncated {}
        close(reader)

        do { try Frames.write(STDOUT_FILENO, Data(count: Frames.limit + 1)); fatalError("上限を超えるメッセージを書いた") } catch Frames.Failure.tooLong {}
    }

    /// ソケットにつなぐ試験用の相手。
    static func connectTo(_ path: String) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            let bytes = Array(path.utf8)
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        require(result == 0, "ソケットへの接続")
        return fd
    }

    /// 本体のメインスレッドを止めずに、相手からの応答を一件待つ。
    static func readReply(_ fd: Int32) async -> BrowserReply? {
        let frame = await Task.detached { try? Frames.read(fd) }.value
        return frame.flatMap { try? JSONDecoder().decode(BrowserReply.self, from: $0) }
    }

    /// ソケットの待ち受け。ディレクトリの権限、パスの長さ、二つ目の本体、ほかのファイルの扱い、相手の確認、切断を確かめる。
    @MainActor
    static func checkBrowserLink(at file: URL, password: String) async throws {
        try VaultFile.write(try VaultCodec.transform(2, browserFixture(), Data(password.utf8)), to: file, expected: nil)
        let session = VaultSession()
        var dismissed = 0
        var shown = 0
        var answer: (@MainActor (Int?) -> Void)?
        let approval = BrowserApproval(session: session, present: { _, done in
            shown += 1
            answer = { row in _ = done(row.map { .approve(row: $0) } ?? .cancel) }
            return { dismissed += 1 }
        }, checkIdle: {})
        // ソケットのパスは104バイトまでなので、短い一時ディレクトリを使う。
        let base = URL(fileURLWithPath: "/tmp").appendingPathComponent("kt-\(getpid())-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: base) }
        require(mkdir(base.path, 0o700) == 0, "一時ディレクトリ")
        func directory(_ name: String, mode: mode_t = 0o700) -> URL {
            let url = base.appendingPathComponent(name)
            require(mkdir(url.path, mode) == 0 && chmod(url.path, mode) == 0, "ディレクトリ \(name)")
            return url
        }
        func failure(_ link: BrowserLink) -> BrowserLink.Failure? {
            do { try link.start(); return nil } catch let error as BrowserLink.Failure { return error } catch { return nil }
        }

        // 権限が 0700 でない、シンボリックリンク、長すぎるパスでは始めない。
        require(failure(BrowserLink(directory: directory("open", mode: 0o755), approval: approval, verify: { _ in true })) == .directory, "0755 のディレクトリ")
        let real = directory("real")
        let link = base.appendingPathComponent("link")
        require(symlink(real.path, link.path) == 0, "シンボリックリンク")
        require(failure(BrowserLink(directory: link, approval: approval, verify: { _ in true })) == .directory, "シンボリックリンクのディレクトリ")
        let deep = directory(String(repeating: "d", count: 90))
        require(failure(BrowserLink(directory: deep, approval: approval, verify: { _ in true })) == .pathTooLong, "長すぎるパス")
        let missing = base.appendingPathComponent("new")
        let created = BrowserLink(directory: missing, approval: approval, verify: { _ in true })
        try created.start()
        var info = stat()
        require(lstat(missing.path, &info) == 0 && info.st_mode & 0o777 == 0o700, "ないディレクトリは 0700 で作る")
        created.stop()

        // ソケットの場所にあるほかのファイルは消さない。
        for (name, make) in [("regular", { (path: String) in FileManager.default.createFile(atPath: path, contents: Data("x".utf8)) }),
                             ("symlink", { (path: String) in symlink("/etc/hosts", path) == 0 })] {
            let dir = directory(name)
            let path = dir.appendingPathComponent("browser.sock").path
            require(make(path), "\(name) を置く")
            require(failure(BrowserLink(directory: dir, approval: approval, verify: { _ in true })) == .occupied, "\(name) があるときは始めない")
            require(lstat(path, &info) == 0 && info.st_mode & S_IFMT != S_IFSOCK, "\(name) を消さない")
        }

        // 二つ目の本体はロックを取れず、一つ目のソケットに触れない。
        var allow = true
        var checks = 0
        let dir = directory("main")
        let first = BrowserLink(directory: dir, approval: approval, verify: { _ in checks += 1; return allow })
        try first.start()
        let second = BrowserLink(directory: dir, approval: approval, verify: { _ in true })
        require(failure(second) == .busy && lstat(first.socketPath, &info) == 0 && info.st_mode & S_IFMT == S_IFSOCK, "二つ目の本体")

        // 保管庫を開いていなければ locked が返る。
        let prepare = Data(#"{"v":2,"op":"prepare","r":"0123456789abcdef-_RQ","origin":"https://login.example.com","fields":"both"}"#.utf8)
        var client = connectTo(first.socketPath)
        try Frames.write(client, prepare)
        require(await readReply(client)?.status == "locked", "ソケット越しの locked")
        require(await readReply(client) == nil, "応答のあとに閉じる")
        close(client)

        // 相手の確認に失敗したら、何も読まずに閉じる。
        allow = false
        client = connectTo(first.socketPath)
        try? Frames.write(client, prepare)
        require(await readReply(client) == nil, "確認に失敗した相手")
        close(client)
        allow = true

        // 上限を超える長さでは接続を切る。
        client = connectTo(first.socketPath)
        var huge = UInt32(Frames.limit + 1)
        _ = write(client, &huge, 4)
        require(await readReply(client) == nil, "上限を超える長さ")
        close(client)

        // 承認を待つあいだに相手が切れたら、承認の画面を閉じる。要求ごとに相手を確かめ直す。
        session.selectFile(file)
        session.unlock(password)
        while session.busy { try await Task.sleep(for: .milliseconds(10)) }
        client = connectTo(first.socketPath)
        try Frames.write(client, prepare)
        try await Task.sleep(for: .milliseconds(100))
        close(client)
        for _ in 0..<100 where dismissed == 0 { try await Task.sleep(for: .milliseconds(10)) }
        require(dismissed == 1, "切断で承認の画面を閉じる")
        // 接続を受け付けたときの確認が通ってから判定を変え、要求のときの確かめ直しで切ることを見る。
        checks = 0
        client = connectTo(first.socketPath)
        for _ in 0..<100 where checks == 0 { try await Task.sleep(for: .milliseconds(10)) }
        require(checks == 1, "接続を受け付けたときの確認")
        allow = false
        try Frames.write(client, prepare)
        require(await readReply(client) == nil && dismissed == 1 && checks == 2, "要求のときに確かめ直す")
        close(client)
        allow = true

        // 承認を待つ接続を残したまま待ち受けをやめると、cancelled を返して閉じ、承認の画面を閉じる。
        let before = shown
        client = connectTo(first.socketPath)
        try Frames.write(client, prepare)
        for _ in 0..<100 where shown == before { try await Task.sleep(for: .milliseconds(10)) }
        require(shown == before + 1, "承認の画面を出す")
        first.stop()
        require(await readReply(client)?.status == "cancelled" && dismissed == 2, "待ち受けをやめると承認を失効させる")
        require(await readReply(client) == nil, "待ち受けをやめると接続を閉じる")
        close(client)
        require(lstat(first.socketPath, &info) != 0, "ソケットを消す")

        // 承認済みの接続を残したまま待ち受けをやめ、すぐに始め直す。古い接続は stale で閉じ、新しい接続に影響しない。
        try first.start()
        client = connectTo(first.socketPath)
        try Frames.write(client, prepare)
        for _ in 0..<100 where shown == before + 1 { try await Task.sleep(for: .milliseconds(10)) }
        answer?(1)
        require(await readReply(client)?.status == "approved", "ソケット越しの承認")
        first.stop()
        try first.start()
        let staleReply = await readReply(client)
        let afterStale = await readReply(client)
        require(staleReply?.status == "stale" && afterStale == nil, "承認済みの接続を失効させる")
        close(client)
        let fresh = connectTo(first.socketPath)
        try Frames.write(fresh, prepare)
        for _ in 0..<100 where shown == before + 2 { try await Task.sleep(for: .milliseconds(10)) }
        require(shown == before + 3, "始め直したあとの接続")
        first.stop()
        require(await readReply(fresh)?.status == "cancelled", "始め直したあとの失効")
        close(fresh)
        try second.start()
        second.stop()
        session.lock()
    }
}
