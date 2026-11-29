import Foundation

struct VaultField: Identifiable {
    let path: [String]
    let label: String
    let original: String
    var value: String
    /// 生成ボタンを出すパスワードの欄か。
    var canGeneratePassword = false
    var id: [String] { path }

    var changed: Bool { !original.utf8.elementsEqual(value.utf8) }

    static func read(_ details: String) -> [VaultField] {
        guard let root = try? JSONSerialization.jsonObject(with: Data(details.utf8)) as? [String: Any] else { return [] }
        var result = [VaultField]()
        func append(_ path: [String], _ label: String, _ value: Any?, password: Bool = false) {
            if let text = value as? String {
                result.append(VaultField(path: path, label: label, original: text, value: text, canGeneratePassword: password))
            }
        }
        for (i, element) in (root["fields"] as? [Any] ?? []).enumerated() {
            guard let field = element as? [String: Any] else { continue }
            let key = field["designation"] as? String ?? field["name"] as? String ?? ""
            let label = ["username": "ユーザー名", "password": "パスワード"][key] ?? key
            // designation があればそれだけで判定し、ユーザー名の欄に type: P が付いていても生成ボタンを出さない。
            // name が username の欄も、type: P より優先してユーザー名として扱う。
            let designation = field["designation"] as? String ?? ""
            let name = field["name"] as? String ?? ""
            let password = designation.isEmpty ? (name == "password" || (field["type"] as? String == "P" && name != "username")) : designation == "password"
            append(["fields", String(i), "value"], label.isEmpty ? "フィールド \(i+1)" : label, field["value"], password: password)
        }
        for (i, element) in (root["sections"] as? [Any] ?? []).enumerated() {
            guard let section = element as? [String: Any] else { continue }
            for (j, element) in (section["fields"] as? [Any] ?? []).enumerated() {
                guard let field = element as? [String: Any] else { continue }
                let title = field["t"] as? String ?? field["n"] as? String ?? "フィールド \(j+1)"
                // 伏せ字の欄（k: concealed）でも PIN などがあるので、内部名が password のものに限る。
                let password = field["k"] as? String == "concealed" && field["n"] as? String == "password"
                append(["sections", String(i), "fields", String(j), "v"], title, field["v"], password: password)
            }
        }
        for key in root.keys.sorted() {
            append([key], key == "notesPlain" ? "ノート" : key, root[key])
        }
        return result
    }
}

extension Entry {
    var categoryName: String {
        switch category {
        case "webforms.WebForm": return "ログイン"
        case "securenotes.SecureNote": return "セキュアノート"
        case "software.License": return "ライセンス"
        case "wallet.financial.CreditCard": return "カード"
        case "identities.Identity": return "個人情報"
        case "system.Tombstone": return "削除記録"
        case "": return "項目"
        default: return category
        }
    }
}

extension Entry {
    /// AgileDump が項目に記録した問題の説明。未知のコードはそのまま返す。
    static func issueDescription(_ code: String) -> String {
        switch code {
        case "item_invalid_or_unreadable": return "項目ファイルを読み取れなかった"
        case "item_decryption_failed": return "項目を復号できなかった"
        case "item_duplicate": return "同じ UUID の項目がほかにもある"
        case "filename_mismatch": return "ファイル名と項目の UUID が一致しない"
        case "item_unindexed": return "索引に載っていない"
        case "deletion_conflict": return "索引と項目で削除フラグが食い違う"
        case "item_deletion_unknown": return "項目の削除フラグを解釈できない"
        default: return code
        }
    }

    /// 救出時の削除フラグを「索引では…、項目では…」の形で説明する。
    var deletionSources: String {
        func text(_ flag: Bool?) -> String { flag.map { $0 ? "削除済み" : "未削除" } ?? "不明" }
        return "索引では\(text(indexDeleted))、項目では\(text(itemDeleted))"
    }
}
