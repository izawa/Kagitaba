import Foundation
import Darwin

/// 本体の Unix ドメインソケット。ネイティブホストからの接続を受け、メッセージを BrowserApproval に渡す。
/// 手順は docs/browser-extension.md の「ソケットの扱い」のとおり。
@MainActor
final class BrowserLink {
    enum Failure: LocalizedError {
        case directory, pathTooLong, busy, occupied, socket
        var errorDescription: String? {
            switch self {
            case .directory: return "連携用のフォルダ（~/Library/Application Support/Kagitaba）が、自分だけが使えるフォルダになっていません。"
            case .pathTooLong: return "連携用のソケットのパスが長すぎます。"
            case .busy: return "ほかの Kagitaba が Chrome 拡張機能と連携しています。"
            case .occupied: return "連携用のソケットの場所に、ほかのファイルがあります。"
            case .socket: return "連携用のソケットを作れませんでした。"
            }
        }
    }

    nonisolated static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Kagitaba", isDirectory: true)
    }

    let directory: URL
    private let approval: BrowserApproval
    /// ソケットの相手が正規のホストか。試験では差し替える。
    let verify: (Int32) -> Bool
    private var lockFD: Int32 = -1
    private var listener: DispatchSourceRead?
    private var connections: [SocketConnection] = []
    /// 同時に受け付ける接続の数。承認の枠は一件なので、少なくてよい。
    static let connectionLimit = 4

    var socketPath: String { directory.appendingPathComponent("browser.sock").path }
    var running: Bool { listener != nil }

    init(directory: URL = BrowserLink.defaultDirectory, approval: BrowserApproval,
         verify: @escaping (Int32) -> Bool = { PeerSignature.matches($0, PeerSignature.host) }) {
        self.directory = directory
        self.approval = approval
        self.verify = verify
    }

    /// 待ち受けを始める。失敗したときは、ほかのファイルに触れずに止まる。
    func start() throws {
        guard !running else { return }
        try prepareDirectory()
        guard socketPath.utf8.count + 1 <= MemoryLayout.size(ofValue: sockaddr_un().sun_path) else { throw Failure.pathTooLong }
        // 別の Kagitaba が待ち受けていれば、ロックを取れない。ロックは待ち受けをやめるまで持つ。
        let lock = open(directory.appendingPathComponent("browser.lock").path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw Failure.directory }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { Darwin.close(lock); throw Failure.busy }
        do {
            try removeStaleSocket()
            let fd = try bindSocket()
            lockFD = lock
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.acceptPending(fd) } }
            source.setCancelHandler { Darwin.close(fd) }
            listener = source
            source.resume()
        } catch {
            Darwin.close(lock)
            throw error
        }
    }

    /// 待ち受けをやめ、受け付けた接続を閉じ、承認を失効させる。
    func stop() {
        guard let source = listener else { return }
        approval.cancelPending()
        approval.reset()
        listener = nil
        source.cancel()
        connections.forEach { $0.close() }
        try? removeStaleSocket()
        Darwin.close(lockFD)
        lockFD = -1
    }

    fileprivate func remove(_ connection: SocketConnection) {
        connections.removeAll { $0 === connection }
    }

    fileprivate var broker: BrowserApproval { approval }

    /// ディレクトリが自分の所有のディレクトリ（シンボリックリンクでない）で、権限が 0700 であることを確かめる。なければ作る。
    private func prepareDirectory() throws {
        var info = stat()
        if lstat(directory.path, &info) != 0 {
            guard errno == ENOENT, mkdir(directory.path, 0o700) == 0, lstat(directory.path, &info) == 0 else { throw Failure.directory }
        }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(), info.st_mode & 0o777 == 0o700 else { throw Failure.directory }
    }

    /// 既存のパスを、シンボリックリンクをたどらずに調べ、自分の所有のソケットのときだけ消す。
    private func removeStaleSocket() throws {
        var info = stat()
        guard lstat(socketPath, &info) == 0 else { return }
        guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == getuid(), unlink(socketPath) == 0 else { throw Failure.occupied }
    }

    private func bindSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.socket }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            let path = Array(socketPath.utf8)
            buffer.copyBytes(from: path)
            buffer[path.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(socketPath, 0o600) == 0, listen(fd, 8) == 0,
              fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0 else {
            Darwin.close(fd)
            throw Failure.socket
        }
        return fd
    }

    private func acceptPending(_ listenFD: Int32) {
        while running {
            let fd = accept(listenFD, nil, nil)
            guard fd >= 0 else { return }
            var on: Int32 = 1
            // 書き込みで SIGPIPE を受けて本体が終了しないようにする。応答の書き込みで本体を長く止めないよう、送信に期限を付ける。
            var timeout = timeval(tv_sec: 2, tv_usec: 0)
            // 承認を待つ2分と take までの10秒を越えて何も届かなければ、読み取りを終える。途中まで届いたメッセージも同じ。
            var idle = timeval(tv_sec: 150, tv_usec: 0)
            guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK) == 0,
                  setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0,
                  setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
                  setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &idle, socklen_t(MemoryLayout<timeval>.size)) == 0,
                  connections.count < Self.connectionLimit, verify(fd) else {
                Darwin.close(fd)   // 相手の確認に失敗したら、何も読まずに閉じる
                continue
            }
            let connection = SocketConnection(fd: fd, link: self)
            connections.append(connection)
            connection.startReading()
            // 一つの操作は、承認を待つ2分と take までの10秒で終わる。それを越えた接続は、途中でも閉じて枠を空ける。
            DispatchQueue.main.asyncAfter(deadline: .now() + 150) { [weak connection] in
                MainActor.assumeIsolated {
                    guard let connection else { return }
                    connection.link?.broker.disconnected(connection)
                    connection.close()
                }
            }
        }
    }
}

/// 受け付けた一つの接続。読み取りは専用のスレッドで行い、メッセージは本体のメインスレッドで処理する。
/// ファイル記述子を閉じるのは読み取りが終わったときだけで、close は shutdown で読み取りを終わらせる。
@MainActor
final class SocketConnection: BrowserConnection {
    private let fd: Int32
    fileprivate weak var link: BrowserLink?
    private var closed = false

    init(fd: Int32, link: BrowserLink) {
        self.fd = fd
        self.link = link
    }

    @discardableResult func send(_ reply: BrowserReply) -> Bool {
        guard !closed, let body = try? JSONEncoder().encode(reply) else { return false }
        return (try? Frames.write(fd, body)) != nil
    }

    func close() {
        guard !closed else { return }
        closed = true
        shutdown(fd, SHUT_RDWR)
        link?.remove(self)
    }

    func startReading() {
        let fd = fd
        Thread.detachNewThread { [self] in
            // 上限を超える長さ、途中の EOF、読み取りの失敗では、そこで接続を終える。
            // メッセージを積み上げないよう、一件の処理が終わってから次を読む。
            let handled = DispatchSemaphore(value: 0)
            while let frame = try? Frames.read(fd) {
                DispatchQueue.main.async { MainActor.assumeIsolated { self.deliver(frame) }; handled.signal() }
                handled.wait()
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.finish() } }
        }
    }

    private func deliver(_ frame: Data) {
        guard !closed, let link else { return }
        // 要求を受け取るたびに相手を確かめ直し、署名が合わなくなっていれば切る。
        guard link.verify(fd) else {
            link.broker.disconnected(self)
            return close()
        }
        link.broker.receive(frame, from: self)
    }

    private func finish() {
        if !closed {
            closed = true
            link?.broker.disconnected(self)
            link?.remove(self)
        }
        Darwin.close(fd)
    }
}

/// Chrome がネイティブホストを探す登録ファイル。連携を入れると書き、切ると消す。
enum ChromeHostRegistration {
    static var file: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Google/Chrome/NativeMessagingHosts/\(BrowserExtension.hostName).json")
    }

    /// このアプリに同梱したホストの絶対パスで書く。アプリを移したときも、起動時に書き直す。
    static func write(hostPath: String = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/kagitaba-chrome-host").path) throws {
        let manifest: [String: Any] = ["name": BrowserExtension.hostName, "description": "Kagitaba", "path": hostPath,
                                       "type": "stdio", "allowed_origins": [BrowserExtension.origin]]
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            .write(to: file, options: .atomic)
    }

    static func remove() {
        try? FileManager.default.removeItem(at: file)
    }
}
