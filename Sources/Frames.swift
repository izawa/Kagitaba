import Foundation
import Darwin

/// Native Messaging の形式のメッセージ。UTF-8 の JSON の前に、バイト数をネイティブのバイト順の32ビットで置く。
/// 本体とネイティブホストで共有し、標準入出力とソケットの両方で使う。
enum Frames {
    static let limit = 64 * 1024

    enum Failure: Error { case tooLong, truncated, io }

    /// 一件を読む。相手が何も送らずに閉じたら nil。長さは、領域を確保する前に上限と比べる。
    static func read(_ fd: Int32) throws -> Data? {
        var header = [UInt8](repeating: 0, count: 4)
        let got = try fill(fd, &header, allowEmpty: true)
        if got == 0 { return nil }
        let length = header.withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self)) }
        guard length <= limit else { throw Failure.tooLong }
        var body = [UInt8](repeating: 0, count: length)
        _ = try fill(fd, &body, allowEmpty: false)
        return Data(body)
    }

    /// 一件を書く。書ききれなければ投げる。
    static func write(_ fd: Int32, _ body: Data) throws {
        guard body.count <= limit else { throw Failure.tooLong }
        var length = UInt32(body.count)
        var bytes = [UInt8](Data(bytes: &length, count: 4) + body)
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeMutableBytes { Darwin.write(fd, $0.baseAddress! + offset, $0.count - offset) }
            if written < 0, errno == EINTR { continue }
            guard written > 0 else { throw Failure.io }
            offset += written
        }
    }

    /// buffer を埋めるまで読む。allowEmpty なら、最初のバイトの前の EOF を 0 として返す。途中の EOF は truncated。
    private static func fill(_ fd: Int32, _ buffer: inout [UInt8], allowEmpty: Bool) throws -> Int {
        var offset = 0
        while offset < buffer.count {
            let got = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + offset, $0.count - offset) }
            if got < 0, errno == EINTR { continue }
            if got < 0 { throw Failure.io }
            if got == 0 {
                if offset == 0, allowEmpty { return 0 }
                throw Failure.truncated
            }
            offset += got
        }
        return offset
    }
}
