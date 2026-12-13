import Foundation

extension RoundTrip {
    /// 項目の種類と、Kagitaba で追加した欄の追加・改名・削除を確かめる。
    @MainActor
    static func checkItemTemplates() throws {
        func document(_ items: [String]) throws -> VaultDocument {
            try VaultDocument(Data(([#"{"kind":"header","schema":2}"#] + items + [#"{"kind":"summary","summary":{}}"#]).joined(separator: "\n").utf8 + [10]))
        }
        func reload(_ doc: VaultDocument) throws -> VaultDocument { try VaultDocument(doc.serialized()) }
        func details(_ doc: VaultDocument, _ id: Int) throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: Data(doc.details(id).utf8)) as! [String: Any]
        }

        // 雛形ごとに、種類と欄の顔ぶれが保存後も残る。
        let expected: [ItemTemplate: (String, [String])] = [
            .login: ("ログイン", ["ユーザー名", "パスワード", "ノート"]),
            .secureNote: ("セキュアノート", ["ノート"]),
            .creditCard: ("カード", ["名義", "カード番号", "有効期限", "セキュリティコード", "暗証番号", "ノート"]),
            .license: ("ライセンス", ["ライセンスキー", "登録名", "メールアドレス", "ノート"]),
            .wireless: ("無線 LAN", ["ネットワーク名", "パスワード", "ノート"]),
        ]
        var doc = try document([])
        for template in ItemTemplate.allCases {
            let id = try doc.add(template)
            doc = try reload(doc)
            guard let entry = doc.entries.first(where: { $0.id == id }) else { fatalError("雛形の項目") }
            let fields = VaultField.read(try doc.details(id))
            require(entry.category == template.typeName && entry.categoryName == expected[template]!.0 && entry.editable, "\(template.name)の種類")
            require(fields.map(\.label) == expected[template]!.1, "\(template.name)の欄")
            require(fields.filter(\.canGeneratePassword).map(\.label) == (template == .login || template == .wireless ? ["パスワード"] : []), "\(template.name)の生成ボタン")
            require(!fields.contains(where: \.custom), "\(template.name)の雛形の欄は追加した欄ではない")
            require(fields.filter(\.multiline).map(\.label) == ["ノート"], "\(template.name)の複数行の欄はノートだけ")
        }

        // 元データの種類は vault_category より優先し、墓標は食い違う vault_category があっても読み取り専用。
        let tombstone = Data(#"{"typeName":"system.Tombstone","title":"墓標"}"#.utf8).base64EncodedString()
        let migrated = Data(#"{"typeName":"securenotes.SecureNote","title":"移行"}"#.utf8).base64EncodedString()
        let mixed = try document([
            #"{"kind":"item","status":"recovered","id":"T","source_base64":"\#(tombstone)","vault_category":"webforms.WebForm","details":{}}"#,
            #"{"kind":"item","status":"recovered","id":"M","source_base64":"\#(migrated)","vault_category":"wallet.financial.CreditCard","details":{}}"#,
        ])
        require(mixed.entries[0].category == "system.Tombstone" && !mixed.entries[0].editable, "墓標は読み取り専用のまま")
        require(mixed.entries[1].category == "securenotes.SecureNote", "元データの種類を優先する")

        // 見えない数値の欄を含む節と、追加した欄の節。添字 2 と 10 を消し、5 を改名し、1つ足し、ほかの節の値も変える。
        let customFields = (0...10).map { #"{"k":"string","n":"kagitaba_\#($0)","t":"欄\#($0)","v":"値\#($0)"}"# }.joined(separator: ",")
        let row = #"{"kind":"item","status":"recovered","id":"S","vault_title":"構造","future":98765432109876543210,"details":{"sections":[{"name":"other","fields":[{"k":"string","n":"pin","t":"番号","v":"0000"},{"k":"number","n":"size","t":"大きさ","v":12345678901234567890}]},{"name":"kagitaba_custom","title":"追加した欄","fields":[\#(customFields)]}],"extra":99999999999999999999}}"#
        var structured = try document([row])
        let id = structured.entries[0].id
        try structured.change(id, .init(fields: [.init(path: ["sections", "0", "fields", "0", "v"], value: "1234")],
                                        rename: [.init(path: ["sections", "1", "fields", "5"], label: "改名した欄")],
                                        remove: [["sections", "1", "fields", "2"], ["sections", "1", "fields", "10"]],
                                        add: [.init(key: "new1", label: "足した欄", concealed: true, value: "秘密")]))
        structured = try reload(structured)
        let line = String(decoding: try structured.serialized(), as: UTF8.self)
        require(line.contains("98765432109876543210") && line.contains("12345678901234567890") && line.contains("99999999999999999999"), "大きな数値を保つ")
        let after = VaultField.read(try structured.details(id))
        let custom = after.filter(\.custom)
        require(custom.map(\.label) == ["欄0", "欄1", "欄3", "欄4", "改名した欄", "欄6", "欄7", "欄8", "欄9", "足した欄"], "追加した欄の削除・改名・追加の対象")
        require(custom.map(\.value) == ["値0", "値1", "値3", "値4", "値5", "値6", "値7", "値8", "値9", "秘密"] && custom.last!.concealed, "追加した欄の値")
        require(after.first(where: { $0.label == "番号" })?.value == "1234" && !after.first(where: { $0.label == "番号" })!.custom, "ほかの節の値の変更")
        let sections = try details(structured, id)["sections"] as! [[String: Any]]
        require(sections.count == 2 && (sections[0]["fields"] as! [Any]).count == 2, "ほかの節の欄はそのまま")

        // 追加した欄の節がなければ作る。移行した項目にも欄を足せる。
        var fresh = try document([#"{"kind":"item","status":"recovered","id":"F","source_base64":"\#(migrated)","details":{"notesPlain":"メモ"}}"#])
        try fresh.change(fresh.entries[0].id, .init(add: [.init(key: "a", label: "足した欄", concealed: false, value: "値")]))
        let freshFields = VaultField.read(try fresh.details(fresh.entries[0].id))
        require(freshFields.map(\.label) == ["ノート", "足した欄"] && freshFields[1].custom && freshFields[1].value == "値", "節を作って足し、ノートのあとに並べる")

        // 複数行の欄は a.multiline の印で残す。空や1行の値でも印は残り、改名やほかの欄の削除のあとも同じ欄に残る。
        var keys = try document([#"{"kind":"item","status":"recovered","id":"K","details":{"notesPlain":""}}"#])
        let keysDraft = Draft(row: keys.entries[0].id, title: "鍵", website: "", details: try keys.details(keys.entries[0].id), rawMode: false)
        keysDraft.addField(concealed: false)
        keysDraft.addField(concealed: false, multiline: true)
        keysDraft.addField(concealed: false, multiline: true)
        keysDraft.fields[keysDraft.fields.count - 3].label = "コメント"
        keysDraft.fields[keysDraft.fields.count - 2].label = "公開鍵"
        keysDraft.fields[keysDraft.fields.count - 2].value = "ssh-ed25519 AAAA"
        keysDraft.fields[keysDraft.fields.count - 1].label = "秘密鍵"
        require(keysDraft.changes.add?.map(\.multiline) == [false, true, true], "下書きから複数行の指定を渡す")
        try keys.change(keys.entries[0].id, keysDraft.changes)
        keys = try reload(keys)
        var keyFields = VaultField.read(try keys.details(keys.entries[0].id)).filter(\.custom)
        require(keyFields.map(\.label) == ["コメント", "公開鍵", "秘密鍵"] && keyFields.map(\.multiline) == [false, true, true], "空や1行でも複数行の印が残る")
        let keySection = (try details(keys, keys.entries[0].id)["sections"] as! [[String: Any]])[0]["fields"] as! [[String: Any]]
        require(keySection.map { $0["a"] as? [String: String] } == [nil, ["multiline": "yes"], ["multiline": "yes"]]
                && keySection.allSatisfy { $0["k"] as? String == "string" }, "1Password と同じ属性で、テキストの欄として書く")
        let pem = "-----BEGIN KEY-----\r\nAAAA\n\n-----END KEY-----\n"
        try keys.change(keys.entries[0].id, .init(fields: [.init(path: keyFields[2].path, value: pem)],
                                                  rename: [.init(path: keyFields[2].objectPath, label: "秘密鍵（新）")],
                                                  remove: [keyFields[0].objectPath]))
        keys = try reload(keys)
        keyFields = VaultField.read(try keys.details(keys.entries[0].id)).filter(\.custom)
        require(keyFields.map(\.label) == ["公開鍵", "秘密鍵（新）"] && keyFields.allSatisfy(\.multiline), "改名と隣の欄の削除のあとも印が残る")
        require(Array(keyFields[1].value.utf8) == Array(pem.utf8), "改行の種類と空行と末尾の改行を保つ")
        // 改行を含む値でも複数行に見えるので、印そのものを保存済みの JSON で確かめる。
        let keptSection = (try details(keys, keys.entries[0].id)["sections"] as! [[String: Any]])[0]["fields"] as! [[String: Any]]
        require(keptSection.map { $0["a"] as? [String: String] } == [["multiline": "yes"], ["multiline": "yes"]], "値の変更と改名と削除のあとも属性が残る")

        // 移行した欄は、印か改行があれば複数行で見せる。パスワードの欄は改行があっても1行のまま（生成ボタンを使う）。
        let migratedFields = VaultField.read(#"{"fields":[{"designation":"password","value":"a\nb"},{"name":"memo","value":"","a":{"multiline":"yes"}}],"sections":[{"name":"s","fields":[{"k":"string","n":"x","t":"印だけ","v":"1行","a":{"multiline":"yes","other":"keep"}},{"k":"concealed","n":"y","t":"改行だけ","v":"1\n2"},{"k":"string","n":"z","t":"どちらもない","v":"1行"}]}]}"#)
        require(migratedFields.map(\.label) == ["パスワード", "memo", "印だけ", "改行だけ", "どちらもない"] && migratedFields.map(\.multiline) == [false, true, true, true, false], "移行した欄の複数行の判定")

        // 不正な操作では、元の行を丸ごと残す。
        let before = try structured.serialized()
        let invalid: [VaultDocument.Change] = [
            .init(remove: [["sections", "0", "fields", "0"]]),                              // 追加した欄の節ではない
            .init(remove: [["sections", "1", "fields", "0"], ["sections", "1", "fields", "0"]]),  // 同じ欄を二度
            .init(remove: [["sections", "1", "fields", "99"]]),                             // 範囲外
            .init(rename: [.init(path: ["sections", "1", "fields", "0"], label: "")]),        // 空の名前
            .init(details: "{}", add: [.init(key: "b", label: "欄", concealed: false, value: "")]),  // 全体の置き換えと同時
            .init(add: [.init(key: "c", label: "欄", concealed: false, value: ""), .init(key: "c", label: "欄", concealed: false, value: "")]),
        ]
        for change in invalid {
            do { try structured.change(id, change); fatalError("不正な構造の操作を受け付けた: \(change)") } catch {}
            require(try structured.serialized() == before, "不正な操作のあとも元の行を残す")
        }
        // 接頭辞のない欄は、追加した欄の節にあっても消せない。
        var foreign = try document([#"{"kind":"item","status":"recovered","id":"X","details":{"sections":[{"name":"kagitaba_custom","fields":[{"k":"string","n":"other","t":"他","v":"v"}]}]}}"#])
        do { try foreign.change(foreign.entries[0].id, .init(remove: [["sections", "0", "fields", "0"]])); fatalError("接頭辞のない欄を消した") } catch {}
        require(!VaultField.read(try foreign.details(foreign.entries[0].id)).contains(where: \.custom), "接頭辞のない欄は追加した欄ではない")

        // details の直下に new という文字列の欄があっても、新しい欄と取り違えない（以前は適用時に落ちた）。
        var plain = try document([#"{"kind":"item","status":"recovered","id":"N","details":{"new":"古い値","notesPlain":""}}"#])
        let plainDraft = Draft(row: plain.entries[0].id, title: "題", website: "", details: try plain.details(plain.entries[0].id), rawMode: false)
        plainDraft.fields[plainDraft.fields.firstIndex { $0.label == "new" }!].value = "新しい値"
        require(plainDraft.changes.add == nil, "既存の new の欄を新しい欄と取り違えた")
        try plain.change(plain.entries[0].id, plainDraft.changes)
        require(VaultField.read(try plain.details(plain.entries[0].id)).contains { $0.label == "new" && $0.value == "新しい値" }, "new の欄の値の変更")

        // 大文字の Name を持つ節は、追加した欄の節とみなさない。null の sections と fields では欄を足さず、行を変えない。
        for (source, what) in [(#""sections":[{"Name":"kagitaba_custom","fields":[]}]"#, "大文字の Name"),
                               (#""sections":null"#, "null の sections"),
                               (#""sections":[{"name":"kagitaba_custom","fields":null}]"#, "null の fields")] {
            var odd = try document([#"{"kind":"item","status":"recovered","id":"O","vault_title":"元の題","details":{\#(source)}}"#])
            let original = try odd.serialized()
            let change = VaultDocument.Change(title: "新しい題", add: [.init(key: "z", label: "欄", concealed: false, value: "")])
            if what == "大文字の Name" {
                try odd.change(odd.entries[0].id, change)
                let sections = try details(odd, odd.entries[0].id)["sections"] as! [[String: Any]]
                require(sections.count == 2 && sections[1]["name"] as? String == "kagitaba_custom", "大文字の Name の節に足した")
            } else {
                do { try odd.change(odd.entries[0].id, change); fatalError("\(what)に欄を足した") } catch {}
                require(try odd.serialized() == original, "\(what)のときに行を変えた")
            }
        }

        // 値の変更で内部名を書き換えて、対象外の欄を消させない。既存の欄と同じ内部名の欄は足せない。
        var guarded = try document([#"{"kind":"item","status":"recovered","id":"G","details":{"sections":[{"name":"kagitaba_custom","fields":[{"k":"string","n":"other","t":"他","v":"v"},{"k":"string","n":"kagitaba_a","t":"欄","v":"v"}]}]}}"#])
        let guardedBefore = try guarded.serialized()
        do {
            try guarded.change(guarded.entries[0].id, .init(fields: [.init(path: ["sections", "0", "fields", "0", "n"], value: "kagitaba_x")],
                                                            remove: [["sections", "0", "fields", "0"]]))
            fatalError("値の変更で対象を広げて消した")
        } catch {}
        do { try guarded.change(guarded.entries[0].id, .init(add: [.init(key: "a", label: "重複", concealed: false, value: "")])); fatalError("内部名がぶつかる欄を足した") } catch {}
        require(try guarded.serialized() == guardedBefore, "拒んだ操作のあとも行を変えない")

        // 保存済みの追加した欄の値と名前を変えてから消すと、消すだけになる。追加した伏せ字の欄は読み直しても生成ボタンを出さない。
        let sequence = Draft(row: id, title: "構造", website: "", details: try structured.details(id), rawMode: false)
        let target = sequence.fields.firstIndex { $0.custom && $0.label == "欄0" }!
        sequence.fields[target].value = "変えた値"
        sequence.fields[target].label = "変えた名前"
        let targetPath = sequence.fields[target].objectPath
        sequence.removeField(sequence.fields[target].id)
        let sequenced = sequence.changes
        require(sequenced.remove == [targetPath] && sequenced.rename == nil && sequenced.fields?.isEmpty == true, "変えてから消すと消すだけ")
        require(VaultField.read(try structured.details(id)).first { $0.label == "足した欄" }?.canGeneratePassword == false, "追加した伏せ字の欄に生成ボタンを出さない")

        // スキーマ 1 でも、食い違う vault_category で墓標を編集できるようにしない。
        let schema1 = try VaultDocument(Data(([#"{"kind":"header","schema":1}"#,
                                               #"{"kind":"item","status":"recovered","id":"T","source_base64":"\#(tombstone)","vault_category":"webforms.WebForm","details":{}}"#,
                                               #"{"kind":"summary","summary":{}}"#]).joined(separator: "\n").utf8 + [10]))
        require(!schema1.entries[0].editable, "スキーマ 1 の墓標は読み取り専用のまま")

        // 詳細 JSON を直接編集するときは、欄の名前を検査しない。
        let raw = Draft(row: id, title: "構造", website: "", details: #"{"sections":[{"name":"kagitaba_custom","fields":[{"k":"string","n":"kagitaba_e","t":"","v":""}]}]}"#, rawMode: true)
        require(raw.labelsValid, "詳細 JSON の編集で欄の名前を検査した")

        // 文字列でない vault_category があっても保管庫を開け、種類の指定なしとして扱う。
        let odd = try document([#"{"kind":"item","status":"recovered","id":"V","vault_category":42,"details":{}}"#])
        require(odd.entries.count == 1 && odd.entries[0].category == "" && odd.entries[0].editable, "文字列でない vault_category")

        // 重複キーのある節や、追加した欄の節の欄に重複キーがあれば、見分けられないので欄を足さない。
        for (source, what) in [(#"[{"name":"kagitaba_custom","title":"a","title":"b","fields":[]}]"#, "節の重複キー"),
                               (#"[{"name":"kagitaba_custom","fields":[{"k":"string","n":"kagitaba_a","n":"kagitaba_b","t":"欄","v":""}]}]"#, "欄の重複キー"),
                               (#"[1]"#, "オブジェクトでない節")] {
            var dup = try document([#"{"kind":"item","status":"recovered","id":"D","details":{"sections":\#(source)}}"#])
            let original = try dup.serialized()
            do { try dup.change(dup.entries[0].id, .init(add: [.init(key: "z", label: "欄", concealed: false, value: "")])); fatalError("\(what)のある項目に欄を足した") } catch {}
            require(try dup.serialized() == original, "\(what)のときに行を変えた")
        }

        // 値の変更で節の name を書き換えて、検証のときと別の節に足させない。
        var moved = try document([#"{"kind":"item","status":"recovered","id":"W","details":{"sections":[{"name":"kagitaba_custom","fields":[]},{"name":"other","fields":[]}]}}"#])
        let movedBefore = try moved.serialized()
        do {
            try moved.change(moved.entries[0].id, .init(fields: [.init(path: ["sections", "0", "name"], value: "renamed"),
                                                                 .init(path: ["sections", "1", "name"], value: "kagitaba_custom")],
                                                        add: [.init(key: "z", label: "欄", concealed: false, value: "")]))
            fatalError("値の変更で追加先を変えた")
        } catch {}
        require(try moved.serialized() == movedBefore, "追加先を変える要求のあとも行を変えない")

        // 下書き：保存前の欄は消すだけ、保存済みの欄は削除として記録する。追加した欄の名前が空なら適用できない。
        let draft = Draft(row: id, title: "構造", website: "", details: try structured.details(id), rawMode: false)
        draft.addField(concealed: false)
        let added = draft.fields.last!
        draft.removeField(added.id)
        let stored = draft.fields.first { $0.custom }!
        draft.removeField(stored.id)
        draft.removeField(draft.fields.first { !$0.custom }!.id)
        require(draft.changes.add == nil && draft.changes.remove == [stored.objectPath] && draft.fields.contains { $0.label == "番号" }, "下書きの削除")
        draft.addField(concealed: true)
        draft.fields[draft.fields.count - 1].label = "  "
        require(!draft.labelsValid, "空の名前の欄は適用できない")
    }

    /// 種類を選んで項目を作る流れ。キャンセルでは保管庫に足さず、適用すると種類と欄が残る。検索の対象は変えない。
    @MainActor
    static func checkTemplateSession(at file: URL, original: Data, password: String) async throws {
        let session = VaultSession()
        try VaultFile.write(original, to: file, expected: nil)
        session.selectFile(file)
        session.unlock(password)
        while session.busy { try await Task.sleep(for: .milliseconds(10)) }
        let count = session.document!.entries.count
        session.startEdit(new: .creditCard)
        require(session.draft?.template == .creditCard && session.document!.entries.count == count, "下書きの間は足さない")
        session.draft = nil
        require(session.document!.entries.count == count, "キャンセルで足さない")

        session.startEdit(new: .creditCard)
        guard let card = session.draft else { fatalError("カードの下書き") }
        card.title = "架空のカード"
        card.fields[card.fields.firstIndex { $0.label == "カード番号" }!].value = "4111111111111111"
        card.addField(concealed: false)
        card.fields[card.fields.count - 1].label = "発行会社"
        card.fields[card.fields.count - 1].value = "架空の銀行"
        try session.apply(card, card.changes)
        let doc = try VaultDocument(session.document!.serialized())
        guard let entry = doc.entries.first(where: { $0.title == "架空のカード" }) else { fatalError("カードを保存") }
        let fields = VaultField.read(try doc.details(entry.id))
        require(entry.categoryName == "カード" && doc.entries.count == count + 1, "カードの種類")
        require(fields.contains { $0.label == "カード番号" && $0.value == "4111111111111111" } && fields.contains { $0.custom && $0.label == "発行会社" }, "カードの欄")
        require(!entry.matches("4111") && !entry.matches("架空の銀行") && entry.matches("架空のカード"), "カード番号や追加した欄は検索しない")
        session.lock()
    }
}
