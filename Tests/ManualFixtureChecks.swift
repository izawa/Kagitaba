import Foundation

extension RoundTrip {
    // tools/fixture が作る手作業確認用の保管庫が、docs/manual-test.md の期待どおりに読めることを確かめる。
    static func checkManualFixture(_ file: URL) async throws {
        let doc = try VaultDocument(VaultCodec.transform(1, VaultFile.read(file), Data("手作業確認用の架空の合言葉".utf8)))
        let shelves = Dictionary(grouping: doc.entries, by: \.shelf).mapValues { $0.map(\.title) }
        require(shelves[.items]?.count == 7 && shelves[.trash] == ["架空のゴミ箱の項目"] && shelves[.undetermined]?.count == 3, "手作業確認用の振り分け")
        func entry(_ title: String) -> Entry { doc.entries.first { $0.title == title }! }
        require(!entry("架空の削除記録").editable && !entry("架空の読めなかった項目").editable && entry("架空の未確定の項目（食い違い）").editable, "読み取り専用の項目")
        require(entry("架空のショップ").matches("bob-shopper") && entry("架空の未確定の項目（解釈不能）").deletionSources == "索引では削除済み、項目では不明", "検索と削除フラグの説明")
        require(doc.linkedAttachments[entry("架空の重複した項目（一つ目）").id] == nil, "親を決められなかった添付")
        let host = entry("架空の添付つき項目")
        let files = doc.linkedAttachments[host.id] ?? []
        require(files.map(\.name).prefix(3) == ["架空の資料.txt", "架空の画像.png", "架空の書類.pdf"] && files.count == 4, "添付名")
        func renderer(_ index: Int) -> AttachmentRenderer { AttachmentRenderer(record: doc.previewRecord(files[index], for: host)!) }
        guard case .text(let text) = await renderer(0).page(1).content, text == "架空の添付ファイルの本文です。\n二行目です。\n",
              case .image = await renderer(1).page(1).content,
              case .bytes(let hex) = await renderer(3).page(1).content, hex.hasPrefix("0000   00 01 02 03 FF FE FD") else { fatalError("添付の表示内容") }
        let pdf = renderer(2)
        let first = await pdf.page(1), second = await pdf.page(2)
        guard case .image(let one) = first.content, case .image(let two) = second.content, first.pageCount == 2,
              (one.dataProvider!.data! as Data) != (two.dataProvider!.data! as Data) else { fatalError("PDF の2ページ") }
        print("手作業確認用の架空の保管庫を、手順書どおりに読めることを確認しました。")
    }
}
