import Foundation

struct VaultField: Identifiable {
    /// Kagitaba で追加した欄を入れる節の内部名と、追加した欄の内部名の接頭辞（Bridge/main.go と同じ）。
    static let customSection = "kagitaba_custom"
    static let customPrefix = "kagitaba_"

    /// 値のパス。まだ保存していない新しい欄では、JSON のパスと重ならない下書き用のもの。
    let path: [String]
    /// まだ保存していない新しい欄の、下書きの識別子。保存済みの欄では nil。
    let newKey: String?
    let originalLabel: String
    var label: String
    let original: String
    var value: String
    /// 生成ボタンを出すパスワードの欄か。
    var canGeneratePassword = false
    /// Kagitaba で追加した欄か。追加した欄だけ、名前の変更と削除ができる。
    var custom = false
    /// 伏せ字の欄か（追加するときに選ぶ）。
    var concealed = false
    /// 複数行で表示・編集する欄か。ノート、複数行の印（a.multiline）のある欄、改行を含む値の欄が当たる（パスワードの欄は除く）。
    var multiline = false
    var id: [String] { path }

    var isNew: Bool { newKey != nil }
    /// 欄のオブジェクトのパス（値のパスから末尾の "v" を除いたもの）。名前の変更と削除で使う。
    var objectPath: [String] { Array(path.dropLast()) }
    var changed: Bool { !original.utf8.elementsEqual(value.utf8) }
    var renamed: Bool { !originalLabel.utf8.elementsEqual(label.utf8) }

    init(path: [String], label: String, original: String, value: String, canGeneratePassword: Bool = false, custom: Bool = false,
         concealed: Bool = false, multiline: Bool = false, newKey: String? = nil) {
        self.path = path
        self.newKey = newKey
        originalLabel = label
        self.label = label
        self.original = original
        self.value = value
        self.canGeneratePassword = canGeneratePassword
        self.custom = custom
        self.concealed = concealed
        self.multiline = multiline
    }

    /// 下書きに足す新しい欄。
    static func new(concealed: Bool, multiline: Bool = false) -> VaultField {
        let key = UUID().uuidString
        // パスは id にだけ使う。JSON のキーにはならない文字（改行）を含めて、既存の欄のパスと重ならないようにする。
        let label = multiline ? "新しい複数行の欄" : concealed ? "新しい伏せ字の欄" : "新しい欄"
        return VaultField(path: ["\n新しい欄", key], label: label, original: "", value: "",
                          custom: true, concealed: concealed, multiline: multiline, newKey: key)
    }

    static func read(_ details: String) -> [VaultField] {
        guard let root = try? JSONSerialization.jsonObject(with: Data(details.utf8)) as? [String: Any] else { return [] }
        var result = [VaultField]()
        /// 1Password の複数行の印（a.multiline が yes）があるか。
        func marked(_ field: [String: Any]) -> Bool { (field["a"] as? [String: Any])?["multiline"] as? String == "yes" }
        func append(_ path: [String], _ label: String, _ value: Any?, password: Bool = false, custom: Bool = false, concealed: Bool = false,
                    marked: Bool = false) {
            if let text = value as? String {
                // 移行した欄でも、改行を含む値は複数行で見せる。判定は読んだときだけ行い、改行を消しても編集中は切り替えない。
                // パスワードの欄は、生成ボタンを使えるよう1行のままにする。
                let multiline = !password && (marked || path == ["notesPlain"] || text.contains(where: \.isNewline))
                result.append(VaultField(path: path, label: label, original: text, value: text, canGeneratePassword: password,
                                         custom: custom, concealed: concealed, multiline: multiline))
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
            append(["fields", String(i), "value"], label.isEmpty ? "フィールド \(i+1)" : label, field["value"], password: password,
                   marked: marked(field))
        }
        // 追加した欄の節は、ノートなどの直下の欄のあとに読む（編集で足した欄が末尾に入るので、保存の前後で並びを変えない）。
        let sections = (root["sections"] as? [Any] ?? []).enumerated().compactMap { i, element in (element as? [String: Any]).map { (i, $0) } }
        func appendSections(custom customSection: Bool) {
            for (i, section) in sections where (section["name"] as? String == Self.customSection) == customSection {
                for (j, element) in (section["fields"] as? [Any] ?? []).enumerated() {
                    guard let field = element as? [String: Any] else { continue }
                    let title = field["t"] as? String ?? field["n"] as? String ?? "フィールド \(j+1)"
                    let concealed = field["k"] as? String == "concealed"
                    // 伏せ字の欄（k: concealed）でも PIN などがあるので、内部名が password のものに限る。
                    let password = concealed && field["n"] as? String == "password"
                    let custom = customSection && (field["n"] as? String)?.hasPrefix(Self.customPrefix) == true
                    append(["sections", String(i), "fields", String(j), "v"], title, field["v"], password: password, custom: custom, concealed: concealed,
                           marked: marked(field))
                }
            }
        }
        appendSections(custom: false)
        for key in root.keys.sorted() {
            append([key], key == "notesPlain" ? "ノート" : key, root[key])
        }
        appendSections(custom: true)
        return result
    }
}

extension Entry {
    var categoryName: String {
        switch category {
        case "webforms.WebForm": return "ログイン"
        case "securenotes.SecureNote": return "セキュアノート"
        case "software.License", "wallet.computer.License": return "ライセンス"
        case "wallet.financial.CreditCard": return "カード"
        case "identities.Identity": return "個人情報"
        case "wireless.Router": return "無線 LAN"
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

/// 一覧の並べ方の条件。
enum EntryOrder: String, CaseIterable, Identifiable {
    case name, created, updated, referenced
    var id: Self { self }
    var label: String {
        switch self {
        case .name: return "名前"
        case .created: return "作成日"
        case .updated: return "更新日"
        case .referenced: return "参照日"
        }
    }
    /// 日時で並べるか。
    var dated: Bool { self != .name }
}

extension Array where Element == Entry {
    /// 一覧の並べ方。日時のない項目は、昇順でも降順でも末尾に置く。同じ日時の項目どうしは名前の昇順、それでも同じなら行の順にする。
    /// referenced は行番号ごとの参照日時。
    func sorted(by order: EntryOrder, ascending: Bool, referenced: [Int: Int] = [:]) -> [Entry] {
        func date(_ entry: Entry) -> Int? {
            switch order {
            case .name: return nil
            case .created: return entry.createdAt
            case .updated: return entry.updatedAt
            case .referenced: return referenced[entry.id]
            }
        }
        return sorted { a, b in
            if order.dated {
                switch (date(a), date(b)) {
                case let (x?, y?) where x != y: return ascending ? x < y : x > y
                case (_?, nil): return true
                case (nil, _?): return false
                default: break
                }
            }
            let names = a.title.localizedStandardCompare(b.title)
            if names != .orderedSame { return names == (order == .name && !ascending ? .orderedDescending : .orderedAscending) }
            return a.id < b.id
        }
    }
}
