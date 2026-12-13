import Foundation
import CryptoKit

/// この Mac で項目を最後に参照した日時（Unix 秒）の記録。保管庫の外（アプリの設定）に置き、項目を見ただけで保管庫を変えない。
/// 保管庫のパスと項目の識別子は SHA-256 のハッシュにして持ち、タイトルや値は残さない。暗号化はしない。
final class ReferenceLog {
    private static let key = "referenceTimes"
    private let defaults: UserDefaults?
    private var memory: [String: [String: Int]] = [:]

    /// defaults が nil なら、記録をメモリにだけ置く（試験用）。
    init(defaults: UserDefaults?) {
        self.defaults = defaults
    }

    private var all: [String: [String: Int]] {
        get { defaults.map { $0.dictionary(forKey: Self.key) as? [String: [String: Int]] ?? [:] } ?? memory }
        set { if let defaults { defaults.set(newValue, forKey: Self.key) } else { memory = newValue } }
    }

    private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 保管庫ごとの鍵。同じ場所への保存では引き継ぎ、移動や別名保存では別の保管庫として扱う。
    private static func vaultKey(_ url: URL) -> String { hash(url.standardizedFileURL.resolvingSymlinksInPath().path) }

    /// 項目の鍵には保管庫の鍵も含める。別の保管庫にある同じ項目の記録を、設定から突き合わせられないようにする。
    private static func itemKey(_ vault: String, _ item: String) -> String { hash(vault + "\n" + item) }

    func record(vault: URL, item: String, at seconds: Int) {
        let vault = Self.vaultKey(vault)
        all[vault, default: [:]][Self.itemKey(vault, item)] = seconds
    }

    /// 項目の識別子ごとの最後の参照日時。
    func times(vault: URL, items: [Int: String]) -> [Int: Int] {
        let vault = Self.vaultKey(vault)
        let times = all[vault] ?? [:]
        return items.compactMapValues { times[Self.itemKey(vault, $0)] }
    }

    /// すべての保管庫の記録を消す。
    func clear() {
        all = [:]
    }
}
