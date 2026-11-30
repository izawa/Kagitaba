// Chrome での確認に使う、使い捨てのネイティブホスト（製品のホストではない）。
// 一件のメッセージを受け取り、自分を起動したプロセスの署名を記録する。承認役のアプリが動いていれば、承認の画面を出させてその結果も返す。
import Foundation
import Security
import Darwin

let center = DistributedNotificationCenter.default()
let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/KagitabaChromeCheck.log")

func log(_ object: [String: Any]) {
    guard var line = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
    line.append(10)
    if let handle = try? FileHandle(forWritingTo: logURL) {
        handle.seekToEndOfFile()
        handle.write(line)
        try? handle.close()
    } else {
        try? line.write(to: logURL)
    }
}

func parentPID(of pid: pid_t) -> pid_t {
    var info = proc_bsdinfo()
    let size = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
    return size == MemoryLayout<proc_bsdinfo>.size ? pid_t(info.pbi_ppid) : 0
}

/// プロセスの実行形式のパスと、署名の識別子とチーム ID。
func describe(_ pid: pid_t) -> [String: Any] {
    var path = [CChar](repeating: 0, count: 4096)
    proc_pidpath(pid, &path, UInt32(path.count))
    var result: [String: Any] = ["pid": Int(pid), "path": String(cString: path)]
    var code: SecCode?
    var staticCode: SecStaticCode?
    var info: CFDictionary?
    if SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &code) == errSecSuccess, let code,
       SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
       SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
       let info = info as? [String: Any] {
        result["identifier"] = info[kSecCodeInfoIdentifier as String] as? String ?? ""
        result["team"] = info[kSecCodeInfoTeamIdentifier as String] as? String ?? ""
    }
    return result
}

func readMessage() -> [String: Any]? {
    let input = FileHandle.standardInput
    let header = input.readData(ofLength: 4)
    guard header.count == 4 else { return nil }
    let length = header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
    guard length <= 65536 else { return nil }
    let body = input.readData(ofLength: Int(length))
    return try? JSONSerialization.jsonObject(with: body) as? [String: Any]
}

func writeMessage(_ object: [String: Any]) {
    guard let body = try? JSONSerialization.data(withJSONObject: object) else { return }
    var length = UInt32(body.count)
    FileHandle.standardOutput.write(Data(bytes: &length, count: 4) + body)
}

/// 承認役のアプリに承認の画面を出させる。3秒以内に画面を出した知らせがなければ、アプリが動いていないとみなす。
func askPrompt() -> [String: Any] {
    let id = UUID().uuidString
    var shown = false
    var busy = false
    var answer: [String: Any]?
    let observers = [
        center.addObserver(forName: .init("org.izawa.spike.chromecheck.shown"), object: id, queue: nil) { _ in shown = true },
        center.addObserver(forName: .init("org.izawa.spike.chromecheck.busy"), object: id, queue: nil) { _ in busy = true },
        center.addObserver(forName: .init("org.izawa.spike.chromecheck.answer"), object: id, queue: nil) { note in
            answer = note.userInfo as? [String: Any] ?? [:]
        },
    ]
    defer { observers.forEach(center.removeObserver) }
    center.postNotificationName(.init("org.izawa.spike.chromecheck.prompt"), object: id, userInfo: nil, deliverImmediately: true)
    let start = Date()
    while answer == nil, !busy {
        let limit: TimeInterval = shown ? 120 : 3
        if Date().timeIntervalSince(start) > limit { break }
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    // 待つのをやめたら、承認役のアプリに画面を閉じさせ、次の試行に残さない。
    if answer == nil { center.postNotificationName(.init("org.izawa.spike.chromecheck.cancel"), object: id, userInfo: nil, deliverImmediately: true) }
    if let answer { return answer }
    if busy { return ["error": "承認役のアプリが前の画面を表示中だった（この試行は前面化の判定に使わない）"] }
    return ["error": shown ? "承認役のアプリが2分以内に答えなかった（この試行は前面化の判定に使わない）"
                           : "承認役のアプリから3秒以内に知らせが届かなかった（動いていないか、知らせが遅れた）"]
}

let parent = getppid()
var reply: [String: Any] = ["host": describe(getpid()), "parent": describe(parent), "grandparent": describe(parentPID(of: parent)),
                            "arguments": Array(CommandLine.arguments.dropFirst())]
guard let message = readMessage() else {
    log(["time": ISO8601DateFormatter().string(from: Date()), "event": "no_message", "detail": reply])
    exit(1)
}
reply["received"] = message
if message["op"] as? String == "check" { reply["prompt"] = askPrompt() }
log(["time": ISO8601DateFormatter().string(from: Date()), "event": "reply", "detail": reply])
writeMessage(reply)
