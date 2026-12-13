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

        // 参照日は保管庫の外に記録し、保管庫を変えない。一覧の並びに使う値は、取り直すまで変えない。
        require(session.referenceSnapshot.isEmpty, "適用による自動の選択では参照を記録しない")
        let (generation, dirty) = (session.vaultGeneration, session.dirty)
        session.noteReference(id)
        require(session.vaultGeneration == generation && session.dirty == dirty, "参照の記録で保管庫を変えない")
        require(session.referenceSnapshot.isEmpty, "取り直すまで並びの値を変えない")
        session.refreshReferences()
        require(session.referenceSnapshot == [id: 1_800_000_180], "参照日時を取り直す")
        require(entries.sorted(by: .referenced, ascending: true, referenced: [3: 9, 6: 7]).map(\.id) == [6, 3, 2, 4, 1, 5], "参照日で並べる")
        session.clearReferences()
        require(session.referenceSnapshot.isEmpty, "参照履歴を消す")
        session.noteReference(id)
        session.setDeleted(true)
        require(session.document!.entries.first { $0.id == id }!.updatedAt == 1_800_000_180, "ゴミ箱へ移すと更新日時が変わる")
        require(session.referenceSnapshot == [id: 1_800_000_180], "項目を変えると参照日時を取り直す")
        session.lock()
        require(session.referenceSnapshot.isEmpty, "ロックすると参照日時を手放す")

        // 記録は保管庫ごとに分け、識別子のない項目や、パスと UUID の組が重なる項目は記録しない。
        let log = ReferenceLog(defaults: nil)
        let (here, there) = (folder.appendingPathComponent("a.age"), folder.appendingPathComponent("b.age"))
        log.record(vault: here, item: "p\nU", at: 5)
        require(log.times(vault: here, items: [1: "p\nU", 2: "q\nU"]) == [1: 5] && log.times(vault: there, items: [1: "p\nU"]).isEmpty, "保管庫と項目ごとの記録")
        // 設定に残る項目の鍵は保管庫ごとに違い、別の保管庫の同じ項目と突き合わせられない。
        let suite = "kagitaba-reference-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let stored = ReferenceLog(defaults: defaults)
        stored.record(vault: here, item: "p\nU", at: 5)
        stored.record(vault: there, item: "p\nU", at: 6)
        let saved = defaults.dictionary(forKey: "referenceTimes") as! [String: [String: Int]]
        require(saved.count == 2 && Set(saved.values.flatMap(\.keys)).count == 2 && !String(describing: saved).contains("p\nU"), "保管庫ごとに違う鍵で、識別子をそのまま残さない")
        require(ReferenceLog(defaults: defaults).times(vault: there, items: [1: "p\nU"]) == [1: 6], "設定から読み直す")
        let rescued = try document([
            #"{"kind":"item","status":"recovered","id":"U","path":"a/U.1password","details":{}}"#,
            #"{"kind":"item","status":"recovered","id":"U","path":"b/U.1password","details":{}}"#,
            #"{"kind":"item","status":"recovered","id":"V","path":"c/V.1password","details":{}}"#,
            #"{"kind":"item","status":"recovered","id":"V","path":"c/V.1password","details":{}}"#,
            #"{"kind":"item","status":"recovered","details":{}}"#,
            #"{"kind":"item","status":"recovered","id":"W","source_base64":"e30=","path":"","details":{}}"#,
            #"{"kind":"item","status":"recovered","id":"X","details":{}}"#,
        ])
        require(rescued.entries.map(\.referenceIdentity) == ["a/U.1password\nU", "b/U.1password\nU", "c/V.1password\nV", "c/V.1password\nV", nil, nil, "X"],
                "参照履歴の識別子（救出した項目でパスがなければ持たない）")
        require(rescued.referenceIdentities() == [rescued.entries[0].id: "a/U.1password\nU", rescued.entries[1].id: "b/U.1password\nU", rescued.entries[6].id: "X"],
                "重なる識別子の項目は記録しない")
    }
}
