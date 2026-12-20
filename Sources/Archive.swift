import Foundation
import CryptoKit
import Darwin

enum VaultError: LocalizedError {
    case unreadable, format, readOnly, sharedDurability, unlock, seal, invalidDetails, conflict, exists, duplicate, write, busy, durability, limit, backup, reservedName
    case attachmentLimit, attachmentCapacity, attachmentParent, attachmentDuplicate, attachmentData, attachmentACL
    var errorDescription: String? {
        switch self {
        case .attachmentLimit: return "1 ファイルの上限は 4 MiB です。"
        case .attachmentCapacity: return "添付を加えると、復号した保管庫の大きさが 255 MiB を超えます。"
        case .attachmentParent: return "この項目には識別子がないため、ファイルを追加できません。"
        case .attachmentDuplicate: return "同じ識別子の項目が複数あるため、ファイルを追加できません。"
        case .attachmentData: return "添付のデータを読み取れません。"
        case .attachmentACL: return "保存先のフォルダのアクセス権（ACL）により、ほかの利用者もファイルを読める可能性があります。別のフォルダを選んでください。"
        case .unreadable: return "通常のローカルファイルを選び、読み取り権限を確認してください。"
        case .sharedDurability: return "共有保管庫を書き込みましたが、ディスクとの同期に失敗しました。この Mac の記録は進めていません。開き直して中身を確かめてください。"
        case .readOnly: return "この保管庫は閲覧のみで開いています。"
        case .format: return "AgileDump のスキーマ 1 または 2 の保管庫を開いてください。"
        case .unlock: return "復号できません。アーカイブ用のパスフレーズとファイルを確認してください。"
        case .seal: return "暗号化した内容を検証できませんでした。"
        case .invalidDetails: return "詳細には有効な JSON オブジェクトを入力してください。"
        case .conflict: return "開いたあとにファイルが変わりました。編集内容は「別名で保存」で残せます。"
        case .exists: return "同じ名前のファイルがあります。別の名前を指定してください。"
        case .duplicate: return "同じキーが複数あるため、このオブジェクトを通常編集できません。"
        case .write: return "保存できません。保存先の権限、空き容量、ファイル名を確認してください。"
        case .busy: return "保存先のフォルダがロックされています。ほかの Kagitaba が保存している可能性があります。少し待ってから保存し直してください。"
        case .durability: return "保存先を更新しましたが、ディスクとの同期に失敗しました。別名で保存して確認してください。"
        case .limit: return "このアプリで扱える保管庫の上限は 256 MiB です。"
        case .reservedName: return "この名前は Kagitaba がロックファイルや一時ファイルに使います。別の名前を指定してください。"
        case .backup: return "バックアップを作れなかったので、保管庫を更新していません。保存先のフォルダの権限と空き容量を確認してください。編集内容は「別名で保存」で残せます。"
        }
    }
}

enum VaultCodec {
    static let limit = 256 * 1024 * 1024

    static func transform(_ op: Int32, _ input: Data, _ argument: Data = Data()) throws -> Data {
        var output: UnsafeMutablePointer<UInt8>?
        var size = 0
        let status = input.withUnsafeBytes { source in
            argument.withUnsafeBytes { arg in
                KTTransform(op, UnsafeMutablePointer(mutating: source.bindMemory(to: UInt8.self).baseAddress),
                            source.count, UnsafeMutablePointer(mutating: arg.bindMemory(to: UInt8.self).baseAddress),
                            arg.count, &output, &size)
            }
        }
        if status == 2 { throw VaultError.duplicate }
        guard status == 0, let output else {
            switch op {
            case 1, 8: throw VaultError.unlock
            case 2, 7: throw VaultError.seal
            default: throw VaultError.invalidDetails
            }
        }
        return Data(bytesNoCopy: output, count: size, deallocator: .custom { ptr, length in
            memset_s(ptr, length, 0, length)
            free(ptr)
        })
    }
}

struct Entry: Identifiable {
    let id: Int                     // 同一 UUID の項目も別々に扱う。
    let uuid: String
    var title: String
    var website: String
    let category: String
    var deleted: Bool
    var undetermined = false        // 救出時に削除状態を確定できず、まだ利用者も決めていない。
    let editable: Bool
    let status: String
    var issues: [String] = []       // 救出時に AgileDump が記録した問題。
    var indexDeleted: Bool? = nil
    var itemDeleted: Bool? = nil
    var usernames: [String] = []    // 検索に使う。パスワードやノートは検索対象にしない。
    /// Chrome 拡張機能で照合する、項目に加えたログイン先（vault_login_origins）。
    var loginOrigins: [String] = []
    /// vault_login_origins が文字列の配列でない。壊れた値を黙って上書きしないよう、ログイン先を変えられない。
    var loginOriginsBroken = false
    /// 移行元のデータのウェブサイト（source_base64 の location）。旧保管庫では暗号化も認証もされていない。
    var sourceLocation: String? = nil
    /// ウェブサイトを Kagitaba で書いた（vault_url がある）か。
    var websiteWritten = true
    /// この版以降の編集で、利用者がウェブサイトを書いた（vault_url_confirmed）か。
    var websiteConfirmed = false
    /// 作成日時と更新日時（Unix 秒）。Kagitaba が書いた vault_created_at・vault_updated_at を優先し、
    /// なければ移行元のデータの createdAt・updatedAt を使う。分からなければ nil。
    var createdAt: Int? = nil
    var updatedAt: Int? = nil
    /// 救出元のファイルの相対パス（Kagitaba で作った項目にはない）。
    var path: String? = nil
    /// 救出元のデータ（source_base64）を持つか。Kagitaba で作った項目は持たない。
    var rescued = false
    /// この Mac の参照履歴で項目を指す識別子。救出した項目は同じ UUID のものがあるので、パスと組にする。
    /// UUID がないか、救出した項目なのにパスがなければ nil（ほかの項目と見分けられない）。
    var referenceIdentity: String? {
        guard !uuid.isEmpty else { return nil }
        if let path, !path.isEmpty { return "\(path)\n\(uuid)" }
        return rescued ? nil : uuid
    }
    /// Chrome 拡張機能の照合に使えるウェブサイトか。利用者が書いたもの（vault_url_confirmed）か、Kagitaba で書いていて、
    /// 移行元のデータのウェブサイトと（バイト単位で）違うものに限る。以前の版は、どの欄を編集しても location をそのまま
    /// vault_url に写したので、印がなく同じ値なら確かめた証拠にならない。
    var websiteVerified: Bool {
        websiteWritten && (websiteConfirmed || !(sourceLocation.map { Array(website.utf8) == Array($0.utf8) } ?? false))
    }

    enum Shelf: Hashable { case items, trash, undetermined }
    var shelf: Shelf { undetermined ? .undetermined : (deleted ? .trash : .items) }

    /// タイトル、ウェブサイト、ユーザー名のいずれかに部分一致するか。
    func matches(_ query: String) -> Bool {
        query.isEmpty || ([title, website] + usernames).contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

struct VaultDocument {
    private struct Envelope: Decodable {
        let kind: String
    }
    private struct Header: Decodable { let schema: Int }
    private struct Metadata: Decodable {
        let id, status, source_base64, vault_title, vault_url: String?
        let deleted, index_deleted, item_deleted: Bool?
        let issues: [String]?
    }
    /// vault_url_confirmed。真偽値でなければ印がないものとして扱い、保管庫の読み込みを止めない。
    private struct Confirmed: Decodable {
        let confirmed: Bool
        enum CodingKeys: String, CodingKey { case vault_url_confirmed }
        init(from decoder: Decoder) throws {
            confirmed = (try? decoder.container(keyedBy: CodingKeys.self).decode(Bool.self, forKey: .vault_url_confirmed)) ?? false
        }
    }
    // vault_category は種類の表示にだけ使う。文字列でなければ指定なしとして扱い、保管庫の読み込みを止めない。
    private struct Category: Decodable {
        let vault_category: String?
        init(from decoder: Decoder) throws {
            vault_category = try? decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .vault_category)
        }
        enum CodingKeys: String, CodingKey { case vault_category }
    }
    // vault_login_origins は照合にだけ使う。文字列の配列でなければ壊れているとして扱い、保管庫の読み込みは止めない。
    private struct LoginOriginsField: Decodable {
        let origins: [String]
        let broken: Bool
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            if !values.contains(.vault_login_origins) {
                origins = []; broken = false
            } else if let list = try? values.decode([String].self, forKey: .vault_login_origins) {
                origins = list; broken = false
            } else {
                origins = []; broken = true
            }
        }
        enum CodingKeys: String, CodingKey { case vault_login_origins }
    }
    /// 日時として受け付ける Unix 秒（1970年1月1日より後、9999年末まで）。Bridge/main.go と同じ範囲。
    static let timestamps = 1...253_402_300_799
    /// キーがなければ nil、あれば日時（整数でないものや範囲外のものは、分からないものとして .some(nil)）。
    /// 不正な値があるときは、ほかの場所の日時で埋めない。
    static func timestamp<K: CodingKey>(_ values: KeyedDecodingContainer<K>?, _ key: K) -> Int?? {
        guard let values, values.contains(key) else { return nil }
        guard let value = try? values.decode(Int.self, forKey: key), timestamps.contains(value) else { return .some(nil) }
        return value
    }
    // vault_created_at と vault_updated_at は並べ替えにだけ使う。読めなければ日時なしとして扱い、保管庫の読み込みを止めない。
    // 救出元のパス。参照履歴の識別子にだけ使う。文字列でなければないものとして扱う。
    private struct PathField: Decodable {
        let path: String?
        enum CodingKeys: String, CodingKey { case path }
        init(from decoder: Decoder) throws { path = try? decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .path) }
    }
    private struct Times: Decodable {
        let created, updated: Int??
        enum CodingKeys: String, CodingKey { case vault_created_at, vault_updated_at }
        init(from decoder: Decoder) throws {
            let values = try? decoder.container(keyedBy: CodingKeys.self)
            created = VaultDocument.timestamp(values, .vault_created_at)
            updated = VaultDocument.timestamp(values, .vault_updated_at)
        }
    }
    // 読み取り専用かどうかを決める typeName を、表示用のフィールドの型に左右されずに取り出す。
    // 1Password の Agile Keychain の項目は、作成日時と更新日時を Unix 秒で、直下か openContents の中に持つ。
    private struct Source: Decodable {
        let title, typeName, location: String?
        let createdAt, updatedAt: Int??
        enum CodingKeys: String, CodingKey { case title, typeName, location, createdAt, updatedAt, openContents }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            title = try? values.decode(String.self, forKey: .title)
            typeName = try? values.decode(String.self, forKey: .typeName)
            location = try? values.decode(String.self, forKey: .location)
            let open = try? values.nestedContainer(keyedBy: CodingKeys.self, forKey: .openContents)
            createdAt = VaultDocument.timestamp(values, .createdAt) ?? VaultDocument.timestamp(open, .createdAt)
            updatedAt = VaultDocument.timestamp(values, .updatedAt) ?? VaultDocument.timestamp(open, .updatedAt)
        }
    }
    struct StringEdit: Encodable { let path: [String]; let value: String }
    /// Kagitaba で追加した欄の名前の変更。path は欄のオブジェクトのパス（["sections", 節, "fields", 欄]）。
    struct FieldRename: Encodable { let path: [String]; let label: String }
    /// 欄の追加。Kagitaba で追加した欄の節に入る。
    struct FieldAdd: Encodable { let key: String; let label: String; let concealed: Bool; var multiline = false; let value: String }
    struct Change: Encodable {
        var fields: [StringEdit]? = nil
        var title: String? = nil
        var website: String? = nil
        var details: String? = nil
        var deleted: Bool? = nil
        var rename: [FieldRename]? = nil
        /// 削除する、Kagitaba で追加した欄のオブジェクトのパス。
        var remove: [[String]]? = nil
        var add: [FieldAdd]? = nil
        /// 項目のログイン先の一覧（置き換え）。空なら vault_login_origins を消す。
        var loginOrigins: [String]? = nil
        /// 更新日時（Unix 秒）。あれば vault_updated_at に書く。change(_:_:at:) が入れる。
        var updatedAt: Int? = nil
        enum CodingKeys: String, CodingKey {
            case fields, title, website, details, deleted, rename, remove, add
            case loginOrigins = "login_origins", updatedAt = "updated_at"
        }
    }

    private var lines: [Data]
    private(set) var entries: [Entry] = []
    private(set) var attachments = 0
    private(set) var linkedAttachments: [Int: [VaultAttachment]] = [:]

    init(_ data: Data) throws {
        try self.init(lines: data.split(separator: 10).map { Data($0) })
    }

    private init(lines: [Data]) throws {
        let decoder = JSONDecoder()
        self.lines = lines
        guard lines.count >= 2 else { throw VaultError.format }
        var attachmentIndex = AttachmentIndex()
        for (i, line) in lines.enumerated() {
            guard let envelope = try? decoder.decode(Envelope.self, from: line) else { throw VaultError.format }
            if i == 0 {
                guard envelope.kind == "header", let header = try? decoder.decode(Header.self, from: line), [1, 2].contains(header.schema) else { throw VaultError.format }
            } else if i == lines.count - 1 {
                guard envelope.kind == "summary" else { throw VaultError.format }
            } else if ["header", "summary"].contains(envelope.kind) { throw VaultError.format }
            if envelope.kind == "attachment" {
                attachments += 1
                attachmentIndex.register(line: line, index: i)
            } else if envelope.kind == "definition" {
                attachmentIndex.registerDefinition(line)
            }
            if envelope.kind == "item" {
                guard let meta = try? decoder.decode(Metadata.self, from: line) else { throw VaultError.format }
                let source = meta.source_base64.flatMap { Data(base64Encoded: $0) }
                    .flatMap { try? decoder.decode(Source.self, from: $0) }
                // 編集できるかは救出時の元データの種類で決める。種類の表示も元データを優先し、
                // 元データのない Kagitaba で作った項目だけ vault_category を使う。
                let sourceCategory = source?.typeName ?? ""
                let category = sourceCategory.isEmpty ? (try? decoder.decode(Category.self, from: line))?.vault_category ?? "" : sourceCategory
                let editable = meta.status == "recovered" && sourceCategory != "system.Tombstone"
                let issues = meta.issues ?? []
                // AgileDump は削除フラグが矛盾する項目や解釈できない項目で deleted を出力しない。
                let undetermined = meta.deleted == nil && issues.contains { ["deletion_conflict", "item_deletion_unknown"].contains($0) }
                let origins = try? decoder.decode(LoginOriginsField.self, from: line)
                let times = try? decoder.decode(Times.self, from: line)
                entries.append(Entry(id: i, uuid: meta.id ?? "", title: meta.vault_title ?? source?.title ?? "名称未設定",
                                     website: meta.vault_url ?? source?.location ?? "", category: category, deleted: meta.deleted ?? false,
                                     undetermined: undetermined, editable: editable, status: meta.status ?? "", issues: issues,
                                     indexDeleted: meta.index_deleted, itemDeleted: meta.item_deleted, usernames: Self.usernames(in: line),
                                     loginOrigins: origins?.origins ?? [], loginOriginsBroken: origins?.broken ?? true,
                                     sourceLocation: source?.location, websiteWritten: meta.vault_url != nil,
                                     websiteConfirmed: (try? decoder.decode(Confirmed.self, from: line))?.confirmed ?? false,
                                     createdAt: (times?.created ?? source?.createdAt) ?? nil,
                                     updatedAt: (times?.updated ?? source?.updatedAt) ?? nil,
                                     path: (try? decoder.decode(PathField.self, from: line))?.path, rescued: meta.source_base64 != nil))
            }
        }
        linkedAttachments = attachmentIndex.linked(to: entries)
    }

    /// 新しく使い始める利用者のための空の保管庫。救出元も救出時の集計もないので、最小の header と summary だけを持つ。
    static func empty() throws -> VaultDocument {
        try VaultDocument(Data("{\"kind\":\"header\",\"schema\":2}\n{\"kind\":\"summary\"}\n".utf8))
    }

    /// 行番号ごとの、参照履歴の識別子。識別子がないか、ほかの項目と重なる項目は含めない（どちらの記録か分からない）。
    func referenceIdentities() -> [Int: String] {
        let pairs = entries.compactMap { entry in entry.referenceIdentity.map { (entry.id, $0) } }
        let counts = Dictionary(pairs.map { ($0.1, 1) }, uniquingKeysWith: +)
        return Dictionary(uniqueKeysWithValues: pairs.filter { counts[$0.1] == 1 })
    }

    func previewRecord(_ attachment: VaultAttachment, for entry: Entry) -> Data? {
        guard attachment.available, linkedAttachments[entry.id]?.contains(attachment) == true else { return nil }
        return lines[attachment.id]
    }

    func details(_ id: Int) throws -> String {
        guard lines.indices.contains(id) else { throw VaultError.format }
        return String(decoding: try VaultCodec.transform(3, lines[id]), as: UTF8.self)
    }

    /// 項目を変える。at を渡すと、その時刻を更新日時として書く（中身を実際に変えたときだけ渡す）。
    mutating func change(_ id: Int, _ change: Change, at time: Date? = nil) throws {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].editable else { throw VaultError.format }
        if change.loginOrigins != nil, entries[index].loginOriginsBroken { throw VaultError.invalidDetails }
        var change = change
        if let time { change.updatedAt = Self.seconds(time) }
        lines[id] = try VaultCodec.transform(3, lines[id], JSONEncoder().encode(change))
        if let updated = change.updatedAt { entries[index].updatedAt = updated }
        if let origins = change.loginOrigins { entries[index].loginOrigins = origins }
        if let title = change.title { entries[index].title = title }
        if let website = change.website {
            entries[index].website = website
            entries[index].websiteWritten = true
            entries[index].websiteConfirmed = true
        }
        if let deleted = change.deleted { entries[index].deleted = deleted; entries[index].undetermined = false }
        entries[index].usernames = Self.usernames(in: lines[id])
    }

    static func seconds(_ time: Date) -> Int { Int(time.timeIntervalSince1970.rounded(.down)) }

    static func makeID() -> String { UUID().uuidString.replacingOccurrences(of: "-", with: "") }

    /// 種類を選んで新しい項目を作る。種類は Kagitaba 独自のフィールド vault_category に書く。at を渡すと、作成日時と更新日時に書く。
    mutating func add(_ template: ItemTemplate = .login, at time: Date? = nil, uuid: String = Self.makeID()) throws -> Int {
        let id = lines.count - 1
        var row: [String: Any] = ["kind": "item", "status": "recovered", "id": uuid, "vault_title": "新規項目",
                                  "vault_category": template.typeName, "details": template.details]
        let seconds = time.map(Self.seconds)
        if let seconds { row["vault_created_at"] = seconds; row["vault_updated_at"] = seconds }
        lines.insert(try JSONSerialization.data(withJSONObject: row), at: id)
        entries.append(Entry(id: id, uuid: uuid, title: "新規項目", website: "", category: template.typeName, deleted: false, editable: true,
                             status: "recovered", createdAt: seconds, updatedAt: seconds))
        return id
    }

    /// 関連付けと同じく、大文字と小文字を区別せずに親を確かめる。
    func checkAttachmentParent(_ uuid: String, row: Int?) throws {
        guard !uuid.isEmpty else { throw VaultError.attachmentParent }
        let key = uuid.uppercased()
        guard !entries.contains(where: { $0.id != row && $0.uuid.uppercased() == key }) else { throw VaultError.attachmentDuplicate }
        if let row {
            guard let entry = entries.first(where: { $0.id == row }), entry.uuid == uuid, entry.editable,
                  entry.shelf != .trash else { throw VaultError.format }
        }
    }

    /// 項目を編集したあとの行と、下書きの添付を含めて数える。取り除くだけなら通常の上限を使う。
    func checkAttachments(for row: Int, adding: [PendingAttachment], removing: Set<Int>) throws {
        guard let entry = entries.first(where: { $0.id == row }) else { throw VaultError.format }
        try checkAttachmentParent(entry.uuid, row: row)
        let removable = (linkedAttachments[row] ?? []).filter { $0.source == .vault }.map(\.id)
        guard adding.allSatisfy({ $0.parent == entry.uuid }), removing.isSubset(of: removable) else { throw VaultError.format }
        guard !adding.isEmpty else { return }
        let size = Self.serializedSize(lines) + adding.reduce(0) { $0 + $1.line.count + 1 }
            - removing.reduce(0) { $0 + lines[$1].count + 1 }
        try Self.checkAttachmentCapacity(size)
    }

    private static func checkAttachmentCapacity(_ size: Int) throws {
        guard size <= 255 * 1024 * 1024 else { throw VaultError.attachmentCapacity }
    }

    /// 添付をまとめて変え、編集した項目の新しい行番号を返す。
    mutating func changeAttachments(for row: Int, adding: [PendingAttachment], removing: Set<Int>) throws -> Int {
        guard !adding.isEmpty || !removing.isEmpty else { return row }
        try checkAttachments(for: row, adding: adding, removing: removing)
        try rebuild(removing: removing, adding: adding.map(\.line))
        return row - removing.filter { $0 < row }.count
    }

    /// ゴミ箱の項目の行を取り除く。その項目に関連付けている添付の行と、
    /// その添付と同じ識別子の定義・アイコンの行も取り除く。
    mutating func remove(_ id: Int) throws {
        guard let entry = entries.first(where: { $0.id == id }), entry.editable, entry.shelf == .trash else { throw VaultError.format }
        struct Sidecar: Decodable {
            let kind: String
            let id, parent_candidate, path: String?
            // 読み込み時の添付名の対応付けと同じく、ディレクトリ・親候補・識別子の組で照合する。
            var key: [String]? {
                guard let id, let parent_candidate, let path, let slash = path.lastIndex(of: "/") else { return nil }
                return [String(path[..<slash]), parent_candidate.uppercased(), id.uppercased()]
            }
        }
        let attachments = linkedAttachments[id] ?? []
        let keys = Set(attachments.compactMap { try? JSONDecoder().decode(Sidecar.self, from: lines[$0.id]).key })
        var removed = Set([id] + attachments.map(\.id))
        for (i, line) in lines.enumerated() {
            if let row = try? JSONDecoder().decode(Sidecar.self, from: line), ["definition", "icon"].contains(row.kind),
               let key = row.key, keys.contains(key) { removed.insert(i) }
        }
        try rebuild(removing: removed)
    }

    /// 行番号が変わるので、項目と添付の対応を作り直す。失敗したときは元の状態を保つ。
    private mutating func rebuild(removing: Set<Int>, adding: [Data] = []) throws {
        var rows = lines.enumerated().compactMap { removing.contains($0.offset) ? nil : $0.element }
        rows.insert(contentsOf: adding, at: rows.count - 1)
        guard Self.serializedSize(rows) <= VaultCodec.limit else { throw VaultError.limit }
        self = try VaultDocument(lines: rows)
    }

    /// details.fields のうち、designation（なければ name）が username の文字列値。
    /// 行のほかの部分に解釈できない値があっても読めるよう、必要なフィールドだけを取り出す。
    private static func usernames(in line: Data) -> [String] {
        struct Field: Decodable {
            let designation, name, value: String?
            enum CodingKeys: String, CodingKey { case designation, name, value }
            init(from decoder: Decoder) throws {
                let values = try? decoder.container(keyedBy: CodingKeys.self)
                designation = try? values?.decode(String.self, forKey: .designation)
                name = try? values?.decode(String.self, forKey: .name)
                value = try? values?.decode(String.self, forKey: .value)
            }
        }
        struct Details: Decodable { let fields: [Field]? }
        struct Row: Decodable { let details: Details? }
        let fields = (try? JSONDecoder().decode(Row.self, from: line))?.details?.fields ?? []
        return fields.compactMap { ($0.designation ?? $0.name) == "username" ? $0.value : nil }
    }

    private static func serializedSize(_ lines: [Data]) -> Int { lines.reduce(0) { $0 + $1.count + 1 } }

    /// header と summary を除いた行（項目、添付など）を、順序を変えずに LF でつないだもの。共有用の保管庫の本文に使う。
    /// entries から組み立て直すと、項目に結び付いていない添付が失われるので、行をそのまま使う。
    func sharedContent() throws -> Data {
        let inner = lines.dropFirst().dropLast()
        guard Self.serializedSize(Array(inner)) <= VaultCodec.limit else { throw VaultError.limit }
        var result = Data()
        for line in inner { result.append(line); result.append(10) }
        return result
    }

    func serialized() throws -> Data {
        let count = Self.serializedSize(lines)
        guard count <= VaultCodec.limit else { throw VaultError.limit }
        var result = Data(capacity: count)
        for line in lines { result.append(line); result.append(10) }
        return result
    }
}

extension VaultDocument {
    /// 選んだ項目と添付だけを、新しい識別子で summary の直前に加える。
    func importing(from source: VaultDocument, selections: [ImportSelection]) throws -> ImportResult {
        let items = Dictionary(uniqueKeysWithValues: source.entries.map { ($0.id, $0) })
        guard !selections.isEmpty, Set(selections.map(\.itemRow)).count == selections.count else {
            throw SharedVaultError.invalidBackup
        }
        var ids = ImportIDs()
        try ids.reserve(lines)
        try ids.reserve(source.lines)
        var additions: [Data] = []
        var addedRows: [Int] = []
        var children: [Int: [Int]] = [:]
        var nextRow: Int { lines.count - 1 + additions.count }

        func copy(_ row: Int, patch: [String: Any]) throws -> Data {
            let line = source.lines[row]
            guard SharedVault.addedInKagitaba(line) else { throw SharedVaultError.format }
            return try VaultCodec.transform(9, line, JSONSerialization.data(withJSONObject: patch))
        }

        for selection in selections {
            guard let item = items[selection.itemRow] else { throw SharedVaultError.invalidBackup }
            let selected = try selection.attachments(in: source)
            let parent = ids.next()
            let row = nextRow
            var patch: [String: Any] = ["id": parent]
            if item.deleted { patch["deleted"] = false }
            addedRows.append(row)
            additions.append(try copy(item.id, patch: patch))
            for attachment in selected {
                guard let data = try? VaultCodec.transform(4, source.lines[attachment.id]) else { throw VaultError.attachmentData }
                guard data.count <= AttachmentFile.limit else { throw VaultError.attachmentLimit }
                children[row, default: []].append(nextRow)
                additions.append(try copy(attachment.id, patch: ["id": ids.next(), "parent_candidate": parent]))
            }
        }
        let count = additions.count - addedRows.count
        if count > 0 { try Self.checkAttachmentCapacity(Self.serializedSize(lines) + Self.serializedSize(additions)) }
        var document = self
        try document.rebuild(removing: [], adding: additions)
        guard document.entries.count == entries.count + addedRows.count, document.attachments == attachments + count,
              addedRows.allSatisfy({ (document.linkedAttachments[$0] ?? []).map(\.id) == (children[$0] ?? []) }) else {
            throw SharedVaultError.format
        }
        return ImportResult(document: document, addedRows: addedRows, attachmentCount: count)
    }
}

// 同じロックを使うアプリ間では、同じ世代への同時保存は一度だけ成功する。
enum VaultFile {
    static func read(_ url: URL) throws -> Data {
        return try read(at: AT_FDCWD, name: url.path)
    }

    static func read(at directory: Int32, name: String, limit: Int = VaultCodec.limit, exceeded: VaultError = .limit) throws -> Data {
        let fd = openat(directory, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw VaultError.unreadable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw VaultError.unreadable }
        guard info.st_size <= limit else { throw exceeded }
        var result = Data()
        while let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty {
            guard result.count + chunk.count <= limit else { throw exceeded }
            result.append(chunk)
        }
        return result
    }

    /// 保存の結果。synced はディレクトリの同期の成否、backupsLeft は消すべき古いバックアップが残ったかどうか。
    struct Outcome: Sendable {
        var synced = true
        var backupsLeft = false
    }

    /// 上書き保存の前に残すバックアップの世代数。
    static let backupGenerations = 10

    /// 同じ日時の世代に付ける番号の上限。
    private static let maxBackupNumber = 9999

    /// 個人用のバックアップは保管庫と同じフォルダの下に置く。
    static func backupDirectoryName(for name: String) -> String { name + ".backups" }

    enum WritePolicy {
        case personal(purgeBackups: Bool)
        case shared(vaultID: String, backups: URL)
    }

    /// 個人用の保管庫を保存する。purgeBackups のときは前の世代を残さず、置き換えに成功したらバックアップをすべて消す。
    @discardableResult
    static func write(_ encrypted: Data, to url: URL, expected: SHA256.Digest?, purgeBackups: Bool = false) throws -> Outcome {
        try write(encrypted, to: url, expected: expected, policy: .personal(purgeBackups: purgeBackups), check: {}, commit: { _ in })
    }

    static func write(_ encrypted: Data, to url: URL, expected: SHA256.Digest?, policy: WritePolicy,
                      check: () throws -> Void, commit: (Data) throws -> Void) throws -> Outcome {
        // 一時ファイルの名前は保存のたびに掃除するので、保管庫には使わせない。大文字と小文字を区別しないボリュームに備えて小文字で比べる。
        guard !isReserved(url.lastPathComponent) else { throw VaultError.reservedName }
        let dir = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard dir >= 0 else { throw VaultError.write }
        defer { close(dir) }
        guard owned(dir) else { throw VaultError.write }
        let name = url.lastPathComponent
        switch policy {
        case .personal(let purgeBackups):
            let lock = try lockFolder(dir, failure: .write)
            defer { close(lock) }
            // 以前のバージョンではフォルダそのものに排他ロックを取る。その保存を防ぐために共有ロックも試みる。
            // ほかのアカウントがフォルダをロックしても保存を妨げられないよう、取得できなくても保存する。
            _ = flock(dir, LOCK_SH | LOCK_NB)
            return try save(encrypted, in: dir, name: name, expected: expected, prefix: partialPrefix, purgeBackups: purgeBackups)
        case .shared(let vaultID, let backups):
            let fd = open(backups.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw VaultError.backup }
            defer { close(fd) }
            guard owned(fd) else { throw VaultError.backup }
            // バックアップを直接開いて保存すると、古い世代を消すときに保存先も消えるので、同じフォルダには保存しない。
            var a = stat(), b = stat()
            guard fstat(dir, &a) == 0, fstat(fd, &b) == 0, a.st_dev != b.st_dev || a.st_ino != b.st_ino else { throw VaultError.write }
            let lock = try lockFolder(fd, failure: .backup)
            defer { close(lock) }
            try check()
            let prefix = sharedPrefix + vaultID + "-"
            var outcome = try save(encrypted, in: dir, name: name, expected: expected, prefix: prefix, lockedBackups: fd)
            guard outcome.synced else { return outcome }
            try commit(read(at: dir, name: name))
            if expected != nil { outcome.backupsLeft = !prune(fd, keeping: backupGenerations, prefix: prefix) }
            return outcome
        }
    }

    /// 共有用では、呼び出し側でロックしたバックアップのフォルダを読み戻しが終わるまで使う。
    private static func save(_ encrypted: Data, in dir: Int32, name: String, expected: SHA256.Digest?,
                             prefix: String, purgeBackups: Bool = false, lockedBackups: Int32? = nil) throws -> Outcome {
        let swept = sweepPartials(in: dir, prefix: prefix)
        let tmp = try stage(encrypted, in: dir, prefix: prefix)
        defer { unlinkat(dir, tmp, 0) }
        guard let expected else {
            guard linkat(dir, tmp, dir, name, 0) == 0 else { throw errno == EEXIST ? VaultError.exists : VaultError.write }
            return Outcome(synced: fsync(dir) == 0)
        }
        func unchanged() -> Data? {
            guard let current = try? read(at: dir, name: name), SHA256.hash(data: current) == expected else { return nil }
            return current
        }
        guard let current = unchanged() else { throw VaultError.conflict }
        // バックアップを消すときは、ディレクトリがなければ消すものもない。開けないときは残ったものとして伝える。
        var backups: Int32
        var reachable = true
        if let lockedBackups {
            backups = lockedBackups
        } else if purgeBackups {
            (backups, reachable) = existingBackupDirectory(in: dir, for: name)
        } else {
            backups = try backupDirectory(in: dir, for: name)
        }
        defer { if lockedBackups == nil && backups >= 0 { close(backups) } }
        // バックアップのフォルダでも一時ファイルを作って掃除するので、そのフォルダの中の保管庫の保存と重ならないようロックを取る。
        // すべて消すときにロックを取れなければ、本体は更新し、消し残しとして伝える。
        var backupLock: Int32 = -1
        if lockedBackups == nil && backups >= 0 {
            do { backupLock = try lockFolder(backups, failure: .backup) } catch VaultError.backup where purgeBackups {
                close(backups)
                (backups, reachable) = (-1, false)
            }
        }
        defer { if backupLock >= 0 { close(backupLock) } }
        if !purgeBackups {
            try keepBackup(current, in: backups, prefix: prefix)
            // バックアップを書くあいだに、ロックを取らないアプリが本体を変えていないかを確かめ直す。
            guard unchanged() != nil else { throw VaultError.conflict }
        }
        guard renameat(dir, tmp, dir, name) == 0 else { throw VaultError.write }
        // 新しい本体を同期できなかったときは、戻れるように古い世代を消さない。
        guard fsync(dir) == 0 else { return Outcome(synced: false, backupsLeft: purgeBackups) }
        // 共有用では読み戻しや記録の更新に失敗しても取り込み元を残す。呼び出し側で成功後に整理する。
        if lockedBackups != nil { return Outcome() }
        let pruned = backups >= 0 ? prune(backups, keeping: purgeBackups ? 0 : backupGenerations, prefix: prefix) : reachable
        // バックアップをすべて消すときは、保管庫のフォルダに残った一時ファイルも消せたかを含める。
        return Outcome(synced: true, backupsLeft: !pruned || (purgeBackups && !swept))
    }

    private static let partialPrefix = ".kagitaba-", partialSuffix = ".partial"
    private static let sharedPrefix = partialPrefix + "shared-"
    /// 保存の排他に使うロックファイルの名前。フォルダごとに一つ置き、消さない。
    private static let lockName = ".kagitaba.lock"

    /// 保管庫の保存や添付の書き出しに使えない名前か。大文字と小文字を区別しないボリュームに備えて小文字で比べる。
    static func isReserved(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower == lockName || isPartial(lower, prefix: partialPrefix) { return true }
        guard lower.hasPrefix(sharedPrefix) else { return false }
        let id = lower.dropFirst(sharedPrefix.count).prefix(32)
        return id.count == 32 && id.allSatisfy(\.isHexDigit) && isPartial(lower, prefix: sharedPrefix + id + "-")
    }

    /// フォルダの中のロックファイルに排他ロックを取り、その記述子を返す。閉じるとロックを放す。
    /// フォルダそのものに取ると、そのフォルダを読めるほかのアカウントもロックを握れるので、自分だけが開けるファイルに取る。
    /// ロックファイルは、自分が所有し、ほかの利用者に権限も ACL もなく、ほかの名前（ハードリンク）がない空の通常のファイルに限る。
    /// 合わなければ failure を、ほかの Kagitaba が保存中なら busy を投げる。
    static func lockFolder(_ dir: Int32, failure: VaultError) throws -> Int32 {
        let fd = openat(dir, lockName, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw failure }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
              info.st_nlink == 1, info.st_size == 0, !aclAllows(fd) else { close(fd); throw failure }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let busy = errno == EWOULDBLOCK
            close(fd)
            throw busy ? VaultError.busy : failure
        }
        return fd
    }

    /// 拡張 ACL に許可の項目があるか。拒否だけの ACL（ホームのフォルダの既定など）は権限を広げないので問わない。
    /// ACL を読めないときは、許可の項目があるものとして扱う。
    static func aclAllows(_ fd: Int32) -> Bool {
        guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else { return errno != ENOENT }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        var which = Int32(ACL_FIRST_ENTRY.rawValue)
        while acl_get_entry(acl, which, &entry) == 0, let current = entry {
            var tag = ACL_UNDEFINED_TAG
            guard acl_get_tag_type(current, &tag) == 0, tag == ACL_EXTENDED_DENY else { return true }
            which = Int32(ACL_NEXT_ENTRY.rawValue)
        }
        return false
    }

    /// 接頭辞に UUID と .partial が続く名前かどうかを確かめる。
    private static func isPartial(_ name: String, prefix: String) -> Bool {
        guard name.hasPrefix(prefix), name.hasSuffix(partialSuffix) else { return false }
        return UUID(uuidString: String(name.dropFirst(prefix.count).dropLast(partialSuffix.count))) != nil
    }

    /// 個人用と共有用ではロックの範囲が違うため、取得したロックに対応する一時ファイルだけを消す。
    private static func sweepPartials(in dir: Int32, prefix: String) -> Bool {
        var partials: [String] = []
        guard eachName(in: dir, { if isPartial($0, prefix: prefix) { partials.append($0) } }) else { return false }
        guard !partials.isEmpty else { return true }
        return unlinkOwned(partials, in: dir)
    }

    /// 名前のうち、自分が所有する通常のファイルを消してディレクトリを同期する。すべて消せたかどうかを返す。
    private static func unlinkOwned(_ names: [String], in dir: Int32) -> Bool {
        var removedAll = true
        for name in names {
            var info = stat()
            guard fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
                  unlinkat(dir, name, 0) == 0 else { removedAll = false; continue }
        }
        return fsync(dir) == 0 && removedAll
    }

    /// 自分が所有し、ほかの利用者が書き込めないディレクトリかどうか。ACL で許可を足したディレクトリも認めない。
    private static func owned(_ dir: Int32) -> Bool {
        var info = stat()
        return fstat(dir, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && info.st_uid == geteuid() && info.st_mode & 0o022 == 0 && !aclAllows(dir)
    }

    /// 一時ファイルに書いて同期し、読み戻して確かめる。作った一時ファイルの名前を返す。消すのは呼び出し側。
    private static func stage(_ data: Data, in dir: Int32, prefix: String) throws -> String {
        let tmp = prefix + UUID().uuidString + partialSuffix
        let fd = openat(dir, tmp, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw VaultError.write }
        do {
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try file.write(contentsOf: data)
            try file.synchronize()
            try file.seek(toOffset: 0)
            guard try file.readToEnd() == data else { throw VaultError.write }
            try file.close()
        } catch {
            unlinkat(dir, tmp, 0)
            throw error
        }
        return tmp
    }

    /// バックアップのディレクトリを開く。なければ 0700 で作る。シンボリックリンクはたどらない。
    private static func backupDirectory(in dir: Int32, for name: String) throws -> Int32 {
        let backupName = backupDirectoryName(for: name)
        guard mkdirat(dir, backupName, 0o700) == 0 || errno == EEXIST else { throw VaultError.backup }
        let fd = openat(dir, backupName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw VaultError.backup }
        // 作ったときだけでなく毎回同期する。前回の作成で同期に失敗していても、ここで確定させる。
        guard owned(fd), fsync(dir) == 0 else { close(fd); throw VaultError.backup }
        return fd
    }

    /// 既存のバックアップのディレクトリを開く。開けなければ fd は -1 で、reachable はディレクトリがない場合だけ true。
    private static func existingBackupDirectory(in dir: Int32, for name: String) -> (fd: Int32, reachable: Bool) {
        let fd = openat(dir, backupDirectoryName(for: name), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return (-1, errno == ENOENT) }
        guard owned(fd) else { close(fd); return (-1, false) }
        return (fd, true)
    }

    /// 置き換える前の暗号文を、保存した日時の名前で残す。最新の世代と同じ内容なら作らない。
    private static func keepBackup(_ data: Data, in backups: Int32, prefix: String) throws {
        guard let names = backupNames(in: backups) else { throw VaultError.backup }
        let latest = names.last
        // 同じ内容の世代を使うときも、前回の同期の失敗に備えて同期し直す。
        if let latest, (try? read(at: backups, name: latest)) == data {
            guard fsync(backups) == 0 else { throw VaultError.backup }
            return
        }
        let tmp: String
        do { tmp = try stage(data, in: backups, prefix: prefix) } catch { throw VaultError.backup }
        defer { unlinkat(backups, tmp, 0) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        var stem = formatter.string(from: Date()), start = 1
        // 名前の順が保存の順になるようにする。古い世代を消して空いた番号は使わず、時計が戻ったときは最新の世代の日時を使う。
        if let last = latest.flatMap(backupKey), last.stem >= stem { (stem, start) = (last.stem, last.n + 1) }
        // backupKey が読める番号（4桁まで）の中で付ける。付けられなければ、本体を置き換える前に中止する。
        for n in start..<min(start + 100, maxBackupNumber + 1) {
            let name = stem + (n == 1 ? "" : "-\(n)") + ".age"
            if linkat(backups, tmp, backups, name, 0) == 0 {
                guard fsync(backups) == 0 else { throw VaultError.backup }
                return
            }
            guard errno == EEXIST else { throw VaultError.backup }
        }
        throw VaultError.backup
    }

    /// 命名規則に合い、自分が所有する通常のファイルであるバックアップの名前を、古い順に返す。一覧を読めなければ nil。
    static func backupNames(in backups: Int32) -> [String]? {
        var found: [(stem: String, n: Int, name: String)] = []
        var readable = true
        guard eachName(in: backups, { name in
            guard let key = backupKey(name) else { return }
            var info = stat()
            // 属性を読めない名前があれば、一覧を読めなかったものとして扱う。消し残しを見逃さないためである。
            guard fstatat(backups, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { readable = false; return }
            if info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid() { found.append((key.stem, key.n, name)) }
        }), readable else { return nil }
        return found.sorted { ($0.stem, $0.n) < ($1.stem, $1.n) }.map(\.name)
    }

    /// ディレクトリの各項目の名前を渡す。途中で読めなくなったら false を返す。
    private static func eachName(in dir: Int32, _ body: (String) -> Void) -> Bool {
        let copy = dup(dir)
        guard copy >= 0 else { return false }
        guard let stream = fdopendir(copy) else { close(copy); return false }
        defer { closedir(stream) }
        rewinddir(stream)   // dup した記述子は読み出し位置を共有するので、前回の一覧の続きから読まないよう先頭に戻す
        while true {
            errno = 0
            guard let entry = readdir(stream) else { return errno == 0 }
            body(withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) })
        }
    }

    /// 「yyyyMMdd-HHmmss.age」または「yyyyMMdd-HHmmss-n.age」を、日時と番号に分ける。
    private static func backupKey(_ name: String) -> (stem: String, n: Int)? {
        guard name.hasSuffix(".age") else { return nil }
        let parts = name.dropLast(4).split(separator: "-", omittingEmptySubsequences: false)
        let digits = { (part: Substring, count: Int) in part.count == count && part.allSatisfy { $0.isASCII && $0.isNumber } }
        guard parts.count == 2 || parts.count == 3, digits(parts[0], 8), digits(parts[1], 6) else { return nil }
        if parts.count == 2 { return (parts[0] + "-" + parts[1], 1) }
        guard parts[2].count <= 4, let n = Int(parts[2]), n >= 2, n <= maxBackupNumber, String(n) == parts[2] else { return nil }
        return (parts[0] + "-" + parts[1], n)
    }

    /// 古い世代から消し、新しい順に keeping 個を残す。強制終了で残った同じ接頭辞の一時ファイルも消す。
    /// すべて消せたかどうかを返す。
    private static func prune(_ backups: Int32, keeping: Int, prefix: String) -> Bool {
        guard let names = backupNames(in: backups) else { return false }
        let removed = unlinkOwned(Array(names.dropLast(keeping)), in: backups)
        return sweepPartials(in: backups, prefix: prefix) && removed
    }
}
