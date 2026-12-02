// Kagitaba の Chrome 拡張機能のネイティブホスト（Contents/Helpers/kagitaba-chrome-host）。
// Chrome が起動し、拡張機能と本体のあいだでメッセージを中継するだけで、中身は解釈も記録もしない。
// 本体が起動していないときは、利用者が「Chrome から呼ばれたら Touch ID でこの保管庫を開く」を設定している場合に限り、
// このホストを含む Kagitaba.app を裏で起動してつなぎ直す。本体に接続できないか本体の署名が合わなければ app_unavailable を返して終わる。
import Foundation
import Darwin
import Security

func reply(_ status: String) -> Never {
    try? Frames.write(STDOUT_FILENO, Data(#"{"v":2,"status":"\#(status)"}"#.utf8))
    exit(0)
}

/// 本体への接続の結果。absent は本体が待ち受けていない（ソケットがないか、つながらない）とき。
enum Connection {
    case connected(Int32)
    case absent
    case unusable
}

func connectToApp() -> Connection {
    guard let home = getpwuid(getuid())?.pointee.pw_dir else { return .unusable }
    let path = String(cString: home) + "/Library/Application Support/Kagitaba/browser.sock"
    var address = sockaddr_un()
    guard path.utf8.count + 1 <= MemoryLayout.size(ofValue: address.sun_path) else { return .unusable }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
        let bytes = Array(path.utf8)
        buffer.copyBytes(from: bytes)
        buffer[bytes.count] = 0
    }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return .unusable }
    var on: Int32 = 1
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    if connected != 0 {
        let reason = errno
        close(fd)
        return reason == ENOENT || reason == ECONNREFUSED ? .absent : .unusable
    }
    // 相手の署名が合わないときは、起動し直しても直らないので、すぐにあきらめる。
    guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0,
          PeerSignature.matches(fd, PeerSignature.app) else {
        close(fd)
        return .unusable
    }
    return .connected(fd)
}

/// 利用者が、Chrome の要求で自動で開く保管庫を設定しているか（本体の設定を読む。本体は起動しても、この設定と Touch ID の登録で改めて判断する）。
func autoOpenEnabled() -> Bool {
    let app = "org.izawa.Kagitaba" as CFString
    // 連携を切っていれば、本体は待ち受けないので起動しない。
    guard CFPreferencesGetAppBooleanValue("ChromeExtensionLinkEnabled" as CFString, app, nil),
          let value = CFPreferencesCopyAppValue("ChromeAutoOpenVault" as CFString, app) as? String else { return false }
    return !value.isEmpty
}

/// このホストを含む Kagitaba.app（Contents/Helpers の2つ上）を、前に出さずに起動する。すでに動いていれば、それを使う。
func launchApp() -> Bool {
    let app = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    // 起動する前に、Kagitaba の Developer ID の署名を確かめる（識別子だけでは、入れ替えた別のアプリを起動しうる）。
    var code: SecStaticCode?
    var requirement: SecRequirement?
    guard app.pathExtension == "app", SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
          SecRequirementCreateWithString(PeerSignature.app as CFString, [], &requirement) == errSecSuccess, let requirement,
          SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), requirement) == errSecSuccess else { return false }
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-g", "-a", app.path, "--args", "-KagitabaBackground"]
    // 起動の完了は待たない（つなぎ直しの期限だけで、全体の待ち時間を区切る）。
    do { try open.run() } catch { return false }
    return true
}

/// 本体につなぐ。待ち受けていなければ、設定があるときだけ本体を起動し、200 ミリ秒ごとに最大15秒つなぎ直す。
func connectOrLaunch() -> Int32? {
    switch connectToApp() {
    case .connected(let fd): return fd
    case .unusable: return nil
    case .absent: break
    }
    guard autoOpenEnabled(), launchApp() else { return nil }
    for _ in 0..<75 {
        usleep(200_000)
        switch connectToApp() {
        case .connected(let fd): return fd
        case .unusable: return nil
        case .absent: continue
        }
    }
    return nil
}

// Chrome は第1引数に要求元の拡張機能のオリジンを渡す。許した拡張機能と完全に一致しなければ何もしない。
guard CommandLine.arguments.count >= 2, CommandLine.arguments[1] == BrowserExtension.origin else { exit(1) }
signal(SIGPIPE, SIG_IGN)
guard let app = connectOrLaunch() else { reply("app_unavailable") }

// 本体から拡張機能へ。本体が閉じたら終わる。
Thread.detachNewThread {
    while let frame = try? Frames.read(app), (try? Frames.write(STDOUT_FILENO, frame)) != nil {}
    exit(0)
}
// 拡張機能から本体へ。Chrome が閉じたら終わる。
while let frame = try? Frames.read(STDIN_FILENO), (try? Frames.write(app, frame)) != nil {}
exit(0)
