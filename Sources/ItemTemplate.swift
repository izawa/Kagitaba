import Foundation

/// 「＋」で新しく作る項目の種類と、その雛形。details は 1Password の形に合わせ、移行した項目と同じ表示・編集の経路で扱う。
enum ItemTemplate: String, CaseIterable, Identifiable {
    case login, secureNote, creditCard, license, wireless

    var id: String { rawValue }

    /// 項目の vault_category に書く種類。1Password の typeName と同じ文字列。
    var typeName: String {
        switch self {
        case .login: return "webforms.WebForm"
        case .secureNote: return "securenotes.SecureNote"
        case .creditCard: return "wallet.financial.CreditCard"
        case .license: return "wallet.computer.License"   // 旧 1Password の出力例と同じ
        case .wireless: return "wireless.Router"
        }
    }

    var name: String {
        switch self {
        case .login: return "ログイン"
        case .secureNote: return "セキュアノート"
        case .creditCard: return "クレジットカード"
        case .license: return "ソフトウェアライセンス"
        case .wireless: return "無線 LAN"
        }
    }

    /// 新しい項目の details。
    var details: [String: Any] {
        func field(_ kind: String, _ name: String, _ title: String) -> [String: Any] { ["k": kind, "n": name, "t": title, "v": ""] }
        func section(_ name: String, _ fields: [[String: Any]]) -> [String: Any] { ["name": name, "title": "", "fields": fields] }
        switch self {
        case .login:
            return ["fields": [["name": "username", "designation": "username", "value": ""],
                               ["name": "password", "designation": "password", "type": "P", "value": ""]],
                    "notesPlain": ""]
        case .secureNote:
            return ["notesPlain": ""]
        case .creditCard:
            return ["sections": [section("card", [field("string", "cardholder", "名義"), field("string", "ccnum", "カード番号"),
                                                  field("string", "expiry", "有効期限"), field("concealed", "cvv", "セキュリティコード"),
                                                  field("concealed", "pin", "暗証番号")])],
                    "notesPlain": ""]
        case .license:
            return ["sections": [section("license", [field("string", "reg_code", "ライセンスキー"), field("string", "reg_name", "登録名"),
                                                     field("string", "reg_email", "メールアドレス")])],
                    "notesPlain": ""]
        case .wireless:
            // 内部名が password の伏せ字の欄なので、パスワードの生成ボタンが出る。
            return ["sections": [section("wireless", [field("string", "network_name", "ネットワーク名"), field("concealed", "password", "パスワード")])],
                    "notesPlain": ""]
        }
    }
}
