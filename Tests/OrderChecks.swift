import Foundation

extension RoundTrip {
    /// 作成日時と更新日時の読み書きと、一覧の並べ方を確かめる。
    @MainActor
    static func checkOrder(in folder: URL) async throws {
        func document(_ items: [String]) throws -> VaultDocument {
            try VaultDocument(Data(([#"{"kind":"header","schema":2}"#] + items + [#"{"kind":"summary"}"#]).joined(separator: "\n").utf8 + [10]))
        }
        func source(_ json: String) -> String { Data(json.utf8).base64EncodedString() }

        // Kagitaba の日時を優先し、なければ移行元の直下、次に openContents を使う。整数でないものや範囲外のものは日時なし。
        let doc = try document([
            #"{"kind":"item","status":"recovered","id":"A","vault_created_at":100,"vault_updated_at":200,"source_base64":"\#(source(#"{"createdAt":1,"updatedAt":2}"#))","details":{}}"#,
            #"{"kind":"item","status":"recovered","id":"B","source_base64":"\#(source(#"{"createdAt":1216012929,"updatedAt":1216012930}"#))","details":{}}"#,
            #"{"kind":"item","status":"recovered","id":"C","source_base64":"\#(source(#"{"openContents":{"createdAt":300,"updatedAt":400}}"#))","details":{}}"#,
            #"{"kind":"item","status":"recovered","id":"D","vault_created_at":"100","vault_updated_at":1.5,"source_base64":"\#(source(#"{"createdAt":-1,"updatedAt":253402300800}"#))","details":{}}"#,
            #"{"kind":"item","status":"recovered","id":"E","source_base64":"壊れた","details":{}}"#,
            #"{"kind":"item","status":"recovered","id":"F","vault_created_at":null,"vault_updated_at":"不明","source_base64":"\#(source(#"{"createdAt":"x","updatedAt":5,"openContents":{"createdAt":6}}"#))","details":{}}"#,
        ])
        require(doc.entries.map(\.createdAt) == [100, 1216012929, 300, nil, nil, nil], "作成日時の読み取り（不正な値は移行元で埋めない）")
        require(doc.entries.map(\.updatedAt) == [200, 1216012930, 400, nil, nil, nil], "更新日時の読み取り")

        // 並べ方。日時のない項目は昇順でも降順でも末尾に置き、同じ日時なら名前、同じ名前なら行の順にする。
        let entries = [
            Entry(id: 1, uuid: "", title: "b", website: "", category: "", deleted: false, editable: true, status: "", createdAt: 20),
            Entry(id: 2, uuid: "", title: "a", website: "", category: "", deleted: false, editable: true, status: "", createdAt: nil),
            Entry(id: 3, uuid: "", title: "c", website: "", category: "", deleted: false, editable: true, status: "", createdAt: 10),
            Entry(id: 4, uuid: "", title: "a", website: "", category: "", deleted: false, editable: true, status: "", createdAt: 20),
            Entry(id: 5, uuid: "", title: "項目10", website: "", category: "", deleted: false, editable: true, status: "", createdAt: nil),
            Entry(id: 6, uuid: "", title: "項目9", website: "", category: "", deleted: false, editable: true, status: "", createdAt: nil),
        ]
        require(entries.sorted(by: .name, ascending: true).map(\.id) == [2, 4, 1, 3, 6, 5], "名前の昇順（数字は数として比べる）")
        require(entries.sorted(by: .name, ascending: false).map(\.id) == [5, 6, 3, 1, 2, 4], "名前の降順（同じ名前は行の順）")
        require(entries.sorted(by: .created, ascending: true).map(\.id) == [3, 4, 1, 2, 6, 5], "作成日の昇順")
        require(entries.sorted(by: .created, ascending: false).map(\.id) == [4, 1, 3, 2, 6, 5], "作成日の降順（日時なしは末尾）")
        require(entries.sorted(by: .updated, ascending: false).map(\.id) == [2, 4, 1, 3, 6, 5], "更新日がどれもなければ名前の昇順")

        // 0.6.1 までの Kagitaba が書いた行のように、日時を持たない項目を変えても、時刻を渡さなければ日時を書かない。
        var plain = try document([#"{"kind":"item","status":"recovered","id":"P","vault_title":"題","details":{"notesPlain":""}}"#])
        try plain.change(plain.entries[0].id, .init(title: "題"))
        require(!String(decoding: try plain.serialized(), as: UTF8.self).contains("vault_updated_at") && plain.entries[0].updatedAt == nil, "時刻なしの変更")
        try plain.change(plain.entries[0].id, .init(deleted: true), at: Date(timeIntervalSince1970: 1_000.9))
        require(try plain.entries[0].updatedAt == 1000 && VaultDocument(plain.serialized()).entries[0].updatedAt == 1000, "更新日時を書く")
        for invalid in [0, 253_402_300_800] {
            do { try plain.change(plain.entries[0].id, .init(updatedAt: invalid)); fatalError("範囲外の更新日時を受け付けた") } catch {}
        }

        // セッションでは、追加したときに両方を、中身を変えたときだけ更新日時を書く。
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let session = VaultSession(now: { clock })
        func settle() async throws { while session.busy { try await Task.sleep(for: .milliseconds(20)) } }
        session.createVault(at: folder.appendingPathComponent("並べ方の試験.age"), password: "架空の合言葉")
        try await settle()
        session.startEdit(new: .secureNote)
        session.draft!.title = "メモ"
        try session.apply(session.draft!)
        func current() -> Entry { session.current! }
        require(current().createdAt == 1_800_000_000 && current().updatedAt == 1_800_000_000, "追加した項目の日時")
        clock = clock.addingTimeInterval(60)
        session.startEdit()
        try session.apply(session.draft!)
        require(current().updatedAt == 1_800_000_000, "何も変えずに適用しても更新日時を変えない")
        session.startEdit(raw: true)
        session.draft!.raw += "\n"
        try session.apply(session.draft!)
        require(current().updatedAt == 1_800_000_000, "詳細 JSON の前後の空白だけを変えても更新日時を変えない")
        session.startEdit()
        session.draft!.fields[session.draft!.fields.firstIndex { $0.label == "ノート" }!].value = "本文"
        try session.apply(session.draft!)
        require(current().createdAt == 1_800_000_000 && current().updatedAt == 1_800_000_060, "ノートを変えると更新日時だけ変わる")
        clock = clock.addingTimeInterval(60)
        session.startEdit()
        session.draft!.addField(concealed: false)
        try session.apply(session.draft!)
        require(current().updatedAt == 1_800_000_120, "欄を足すと更新日時が変わる")
        clock = clock.addingTimeInterval(60)
        let id = current().id
        session.setDeleted(true)
        require(session.document!.entries.first { $0.id == id }!.updatedAt == 1_800_000_180, "ゴミ箱へ移すと更新日時が変わる")
        session.lock()
    }
}
