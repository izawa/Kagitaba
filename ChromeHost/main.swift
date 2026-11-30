// Kagitaba の Chrome 拡張機能のネイティブホスト（Contents/Helpers/kagitaba-chrome-host）。
// Chrome が起動し、拡張機能と本体のあいだでメッセージを中継するだけで、中身は解釈も記録もしない。
// 本体を起動せず、本体に接続できないか本体の署名が合わなければ app_unavailable を返して終わる。
import Foundation
import Darwin

func reply(_ status: String) -> Never {
    try? Frames.write(STDOUT_FILENO, Data(#"{"v":1,"status":"\#(status)"}"#.utf8))
    exit(0)
}

func connectToApp() -> Int32? {
    guard let home = getpwuid(getuid())?.pointee.pw_dir else { return nil }
    let path = String(cString: home) + "/Library/Application Support/Kagitaba/browser.sock"
    var address = sockaddr_un()
    guard path.utf8.count + 1 <= MemoryLayout.size(ofValue: address.sun_path) else { return nil }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
        let bytes = Array(path.utf8)
        buffer.copyBytes(from: bytes)
        buffer[bytes.count] = 0
    }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    var on: Int32 = 1
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard connected == 0, setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0,
          PeerSignature.matches(fd, PeerSignature.app) else {
        close(fd)
        return nil
    }
    return fd
}

// Chrome は第1引数に要求元の拡張機能のオリジンを渡す。許した拡張機能と完全に一致しなければ何もしない。
guard CommandLine.arguments.count >= 2, CommandLine.arguments[1] == BrowserExtension.origin else { exit(1) }
signal(SIGPIPE, SIG_IGN)
guard let app = connectToApp() else { reply("app_unavailable") }

// 本体から拡張機能へ。本体が閉じたら終わる。
Thread.detachNewThread {
    while let frame = try? Frames.read(app), (try? Frames.write(STDOUT_FILENO, frame)) != nil {}
    exit(0)
}
// 拡張機能から本体へ。Chrome が閉じたら終わる。
while let frame = try? Frames.read(STDIN_FILENO), (try? Frames.write(app, frame)) != nil {}
exit(0)
