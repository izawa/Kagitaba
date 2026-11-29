/// 項目のパスワードを生成する。英大文字・英小文字・数字は必ず1文字以上含め、記号は選べる。
/// 手入力で取り違えやすい 0、O、1、I、l は使わない。
enum PasswordGenerator {
    static let lengths = 8...64
    static let defaultLength = 20
    static let uppercase = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
    static let lowercase = Array("abcdefghijkmnopqrstuvwxyz")
    static let digits = Array("23456789")
    static let symbols = Array("!@#$%*-_")

    static func generate(length: Int, symbols useSymbols: Bool) -> String {
        var random = SystemRandomNumberGenerator()   // Apple の環境では暗号論的に安全な乱数源
        return generate(length: length, symbols: useSymbols, using: &random)
    }

    /// 許可した文字から1文字ずつ一様に選ぶ。必要な文字種が欠けた候補は全体を引き直すので、
    /// 条件を満たす文字列はどれも同じ確率で選ばれる。
    static func generate<R: RandomNumberGenerator>(length: Int, symbols useSymbols: Bool, using random: inout R) -> String {
        let length = min(max(length, lengths.lowerBound), lengths.upperBound)
        let classes = [uppercase, lowercase, digits] + (useSymbols ? [symbols] : [])
        let pool = classes.flatMap { $0 }
        while true {
            let candidate = (0..<length).map { _ in pool[Int.random(in: 0..<pool.count, using: &random)] }
            if classes.allSatisfy({ chars in candidate.contains(where: chars.contains) }) { return String(candidate) }
        }
    }
}
