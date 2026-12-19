import Foundation
import Darwin
import CoreGraphics
import ImageIO

extension RoundTrip {
    static func checkAttachments() async throws {
        let sample = Data("添付の本文です。".utf8)
        func line(_ value: [String: Any]) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
        }
        let def = try line(["filename": "資料.txt"])
        let rows = try [
            line(["kind":"header","schema":2]),
            line(["kind":"attachment","id":"A1","parent_candidate":"AbC","path":"a/default/files/AbC/A1","candidate_base64":sample.base64EncodedString(),
                  "source_base64":Data("元データ".utf8).base64EncodedString()]),
            line(["kind":"item","id":"ABC","status":"recovered","details":[:]]),
            line(["kind":"definition","id":"a1","parent_candidate":"abc","path":"a/default/files/AbC/a1.def","source_base64":Data(def.utf8).base64EncodedString()]),
            line(["kind":"icon","parent_candidate":"abc","id":"A1"]),
            line(["kind":"attachment","id":"A2","parent_candidate":"abc","source_base64":sample.base64EncodedString()]),
            line(["kind":"item","id":"B","status":"recovered","details":[:]]),
            line(["kind":"item","id":"b","status":"recovered","details":[:]]),
            line(["kind":"attachment","id":"B1","parent_candidate":"B","candidate_base64":sample.base64EncodedString()]),
            line(["kind":"attachment","id":"Z1","parent_candidate":"Z","candidate_base64":""]),
            line(["kind":"item","id":"","status":"recovered","details":[:]]),
            line(["kind":"summary","summary":[:]])
        ]
        let data = Data((rows.joined(separator: "\n")+"\n").utf8)
        let doc = try VaultDocument(data)
        let entry = doc.entries[0]
        let linked = doc.linkedAttachments[entry.id] ?? []
        require(doc.linkedAttachments.count == 1 && linked.count == 2, "親が一意の添付のみを関連付け")
        require(linked[0].name == "資料.txt" && linked[1].name == "A2", "添付名")
        require(doc.previewRecord(linked[1], for: entry) == nil && doc.previewRecord(linked[0], for: doc.entries[1]) == nil, "候補なし・別の親")
        guard let record = doc.previewRecord(linked[0], for: entry) else { fatalError("候補行がありません") }
        guard case .text(let actual) = await AttachmentRenderer(record: record).page(1).content else { fatalError("テキスト") }
        let unchanged = try doc.serialized()
        require(Data(actual.utf8) == sample && unchanged == data, "閲覧した候補と未変更の保管庫")
        for parent in doc.entries.dropFirst() {
            let file = try PendingAttachment(name: "試験", data: sample, parent: parent.uuid)
            var copy = doc
            do {
                _ = try copy.changeAttachments(for: parent.id, adding: [file], removing: [])
                fatalError("識別子が空か重複した親に添付できた")
            } catch VaultError.attachmentDuplicate where !parent.uuid.isEmpty {
            } catch VaultError.attachmentParent where parent.uuid.isEmpty {}
            require(try copy.serialized() == data, "追加を断ったときに文書を変えない")
        }
        let damaged = try [
            line(["vault_filename": "名前だけ"]),
            line(["vault_data_base64": "YWJj"]),
            line(["vault_filename": "混在", "vault_data_base64": "YWJj", "candidate_base64": "YWJj"]),
            line(["vault_filename": "混在", "candidate_base64": "YWJj"]),
            line(["vault_filename": "混在", "vault_data_base64": "YWJj", "candidate_base64": NSNull()])
        ].map { #"{"kind":"attachment","parent_candidate":"ABC","# + $0.dropFirst() }
        let broken = try VaultDocument(Data(([rows[0], rows[2]] + damaged + [rows.last!]).joined(separator: "\n").utf8))
        let invalid = broken.linkedAttachments[1]!
        require(invalid.count == damaged.count && invalid.allSatisfy { $0.source == .invalid && broken.previewRecord($0, for: broken.entries[0]) == nil },
                "キーが欠けた行や混ざった行も表示し、プレビューと書き出しを断る")
        for row in damaged {
            for op: Int32 in [4, 5] {
                do { _ = try VaultCodec.transform(op, Data(row.utf8)); fatalError("不完全な添付を読み出せた") } catch {}
            }
        }
        require(VaultAttachment(id: 0, name: "/a:\\b\n.txt", source: .vault).suggestedName == "ab.txt", "保存名の区切りと制御文字を除く")
        func renderer(_ bytes: Data) throws -> AttachmentRenderer {
            AttachmentRenderer(record: Data(try line(["candidate_base64":bytes.base64EncodedString()]).utf8))
        }
        let missing = AttachmentRenderer(record: Data(#"{"source_base64":"YWJj"}"#.utf8))
        guard case .notice = await missing.page(1).content,
              case .notice = await AttachmentRenderer(record: Data(#"{"candidate_base64":"!!!!"}"#.utf8)).page(1).content,
              case .notice = try await renderer(Data()).page(1).content else { fatalError("候補なし・破損・空ファイル") }
        guard case .bytes(let hex) = try await renderer(Data([0,255,1])).page(1).content else { fatalError("バイナリ") }
        require(hex.contains("00 FF 01"), "16進表示")
        let longText = "a" + String(repeating: "界", count: 12000)
        guard case .text(let prefix) = try await renderer(Data(longText.utf8)).page(1).content else { fatalError("長い UTF-8") }
        require(longText.hasPrefix(prefix) && prefix.utf8.count <= 32768, "文字境界")

        let badBoundary = Data(repeating: 65, count: 32767) + Data([255, 65])
        guard case .bytes = try await renderer(badBoundary).page(1).content else { fatalError("不正な UTF-8") }

        let bitmap = CGContext(data:nil,width:12,height:8,bitsPerComponent:8,bytesPerRow:0,
                               space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        bitmap.setFillColor(gray:0.4,alpha:1)
        bitmap.fill(CGRect(x:0,y:0,width:12,height:8))
        let png = NSMutableData()
        let dest = CGImageDestinationCreateWithData(png,"public.png" as CFString,1,nil)!
        CGImageDestinationAddImage(dest,bitmap.makeImage()!,nil)
        require(CGImageDestinationFinalize(dest),"PNG生成")
        guard case .image(let image) = try await renderer(png as Data).page(1).content else { fatalError("画像表示") }
        require(image.width > 0 && image.height > 0,"画像寸法")

        let pdf = NSMutableData()
        var box = CGRect(x:0,y:0,width:100,height:120)
        let context = CGContext(consumer: CGDataConsumer(data:pdf)!,mediaBox:&box,nil)!
        for shade in [CGFloat(0.2), CGFloat(0.8)] {
            context.beginPDFPage(nil)
            context.setFillColor(gray:shade,alpha:1)
            context.fill(box)
            context.endPDFPage()
        }
        context.closePDF()
        let viewer = try renderer(pdf as Data)
        let first = await viewer.page(1), second = await viewer.page(2)
        guard case .image(let one) = first.content, case .image(let two) = second.content else { fatalError("PDF ページ表示") }
        let badPage = await viewer.page(3)
        require(badPage.pageCount == 2, "ページエラー後の移動")
        require(first.pageCount == 2 && second.pageCount == 2 && one.height == 1800 &&
                (one.dataProvider!.data! as Data) != (two.dataProvider!.data! as Data), "別々の PDF ページ")
    }
}

extension RoundTrip {
    @MainActor
    static func checkAttachmentEditing(in folder: URL) async throws {
        let source = folder.appendingPathComponent("試験.txt")
        let file = folder.appendingPathComponent("添付の試験.age")
        let password = "架空の合言葉"
        let first = Data("選んだときの本文".utf8), second = Data([0, 1, 255, 240])
        let header = #"{"kind":"header","schema":1}"#
        let migrated = #"{"kind":"attachment","parent_candidate":"a","id":"M","candidate_base64":"YWJj","source_base64":"ZA=="}"#
        let next = #"{"kind":"item","id":"B","status":"recovered","details":{}}"#
        let summary = #"{"kind":"summary","summary":{"attachments":1}}"#
        // 親より前に添付がある場合も、取り除いたあとに隣の項目を選ばない。
        let rows = [header,
                    #"{"kind":"attachment","parent_candidate":"A","id":"V","vault_filename":"前.txt","vault_data_base64":""}"#,
                    #"{"kind":"item","id":"A","status":"recovered","vault_title":"親","details":{},"vault_updated_at":100}"#,
                    next, migrated, summary]
        let original = Data((rows.joined(separator: "\n") + "\n").utf8)
        try VaultFile.write(VaultCodec.transform(2, original, Data(password.utf8)), to: file, expected: nil)
        var time = Date(timeIntervalSince1970: 200)
        let session = VaultSession(now: { time })
        func settle() async throws {
            while session.busy { try await Task.sleep(for: .milliseconds(20)) }
            require(session.message == nil, "添付の試験で保管庫を開くか保存するときに失敗した")
        }
        func saveAndReopen() async throws {
            session.save(asCopy: false)
            try await settle()
            session.lock()
            session.unlock(password)
            try await settle()
        }
        session.selectFile(file)
        session.unlock(password)
        try await settle()
        session.selection = 2
        session.startEdit()
        let cancelled = session.draft!
        require(session.readiness == .busy && cancelled.savedAttachments.count == 2, "編集している間は Chrome の要求を受け付けない")
        let saved = cancelled.savedAttachments[0], candidate = cancelled.savedAttachments[1]
        cancelled.removeAttachment(candidate)
        require(!cancelled.modified, "移した添付の取り除きを断る")
        cancelled.removeAttachment(saved)
        try first.write(to: source)
        session.readAttachment(source)
        try await settle()
        require(cancelled.addedAttachments.count == 1 && cancelled.removedAttachments == [1], "下書きに追加と取り除きを記録する")
        session.dismissPresentedDraft()
        require(try session.document!.serialized() == original && !session.dirty, "キャンセルすると項目も添付も変わらない")

        session.startEdit()
        let draft = session.draft!
        session.readAttachment(source)
        session.lock()
        require(session.busy && !session.screenLocked && session.draft === draft, "読み込み中は手動でロックできない")
        session.requestAutoLock()
        let requested = session.lockRequests
        session.resume(password)
        require(session.busy && session.screenLocked && session.readiness == .locked, "読み込み中は解除も Chrome からの入力もできない")
        try await settle()
        require(session.lockRequests > requested && session.screenLocked, "読み込みが終わってから保留したロック要求を処理する")
        session.resume(password)
        require(session.presentedDraft === draft && draft.addedAttachments.isEmpty && draft.error.isEmpty, "ロック前の読み込み結果を捨てる")
        session.readAttachment(source)
        try await settle()
        draft.removeAttachment(draft.addedAttachments[0])
        require(!draft.modified, "足してすぐ取り除いた添付は変更に数えない")
        try session.apply(draft)
        require(try session.document!.serialized() == original && !session.dirty, "変更がなければ行も更新日時も保つ")

        session.startEdit()
        session.readAttachment(source)
        try await settle()
        try second.write(to: source)
        session.readAttachment(source)
        try await settle()
        try session.apply(session.draft!)
        require(session.current?.updatedAt == 200 && session.dirty, "添付だけを追加しても更新日時を書く")
        try await saveAndReopen()
        session.selection = 2
        let doc = session.document!, parent = session.current!, files = doc.linkedAttachments[2]!
        let lines = try String(decoding: doc.serialized(), as: UTF8.self).split(separator: "\n").map(String.init)
        require(lines[0] == header && lines[3] == next && lines[4] == migrated && lines.last == summary, "スキーマ、ほかの項目、移した添付、集計を保つ")
        require(files.count == 4 && files[2].name == source.lastPathComponent && files[3].name == files[2].name, "同名の添付を別々に保つ")
        var ids = Set<String>()
        for (offset, bytes) in [first, second].enumerated() {
            let attachment = files[offset + 2]
            let record = doc.previewRecord(attachment, for: parent)!
            let row = try JSONDecoder().decode([String: String].self, from: record)
            let id = row["id"]!
            require(attachment.id == lines.count - 3 + offset && row.count == 5 && row["kind"] == "attachment"
                    && row["parent_candidate"] == "A" && row["vault_filename"] == source.lastPathComponent
                    && id.count == 32 && id.allSatisfy { "0123456789ABCDEF".contains($0) } && ids.insert(id).inserted,
                    "summary の直前に 5 キーだけの行を足し、別々の UUID を付ける")
            require(try VaultCodec.transform(4, record) == bytes && row["vault_data_base64"] == bytes.base64EncodedString(), "開き直して選択時のバイト列と照合する")
            let output = folder.appendingPathComponent("書き出し\(offset).txt")
            try await AttachmentFile.export(record, to: output)
            let attrs = try FileManager.default.attributesOfItem(atPath: output.path)
            require(try Data(contentsOf: output) == bytes && (attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600, "書き出しで内容と権限を確かめる")
        }
        guard case .text(let text) = await AttachmentRenderer(record: doc.previewRecord(files[2], for: parent)!).page(1).content,
              Data(text.utf8) == first else { fatalError("追加したテキストをプレビューできない") }
        require(candidate.exportWarning.contains("1Password") && !saved.exportWarning.contains("1Password"), "移した添付だけに未照合の注意を足す")
        let created = folder.appendingPathComponent("復号候補.txt")
        try await AttachmentFile.export(doc.previewRecord(candidate, for: parent)!, to: created)
        let mode = try FileManager.default.attributesOfItem(atPath: created.path)[.posixPermissions] as? NSNumber
        require(try Data(contentsOf: created) == Data("abc".utf8) && mode?.intValue == 0o600, "復号候補を 0600 で新しいファイルに書き出す")
        try await checkExportFailures(doc.previewRecord(files[2], for: parent)!, vault: file, in: folder)

        time = Date(timeIntervalSince1970: 300)
        let empty = folder.appendingPathComponent("空.txt")
        try Data().write(to: empty)
        session.startEdit()
        let replacement = session.draft!
        replacement.removeAttachment(saved)
        replacement.removeAttachment(files[2])
        session.readAttachment(empty)
        try await settle()
        require(replacement.addedAttachments.count == 1 && replacement.removedAttachments == [1, 5], "同じ下書きで保存済みの添付を取り除き、空のファイルを足す")
        let added = replacement.addedAttachments[0]
        try session.apply(replacement)
        require(session.selection == 1 && session.current?.uuid == "A" && session.current?.updatedAt == 300, "取り除いた行数に合わせて選択を直し、更新日時を書く")
        try await saveAndReopen()
        session.selection = 1
        let reopened = session.document!, updated = session.current!, remaining = reopened.linkedAttachments[1]!
        require(updated.uuid == "A" && reopened.entries.map(\.id) == [1, 2] && remaining.map(\.id) == [3, 4, 5], "開き直して親と隣の項目、添付の行番号を確かめる")
        require(try reopened.previewRecord(remaining[0], for: updated) == Data(migrated.utf8)
                && VaultCodec.transform(4, reopened.previewRecord(remaining[1], for: updated)!) == second, "同名の別の添付と移した行を残す")
        let emptyRecord = reopened.previewRecord(remaining[2], for: updated)!
        require(remaining[2].name == empty.lastPathComponent && emptyRecord == added.line, "新しく足した空のファイルの名前と行を保つ")
        let output = folder.appendingPathComponent("空の書き出し.txt")
        try await AttachmentFile.export(emptyRecord, to: output)
        require(try Data(contentsOf: output).isEmpty, "空の添付を 0 バイトのファイルに書き出す")
        session.selection = session.document!.entries.first { $0.uuid == "B" }!.id
        session.startEdit()
        session.readAttachment(source)
        try await settle()
        try session.apply(session.draft!)
        session.attachmentsOnly = true
        session.startEdit()
        session.draft!.removeAttachment(session.draft!.savedAttachments[0])
        try session.apply(session.draft!)
        require(!session.attachmentsOnly && session.current?.uuid == "B", "最後の添付を取り除いても絞り込みでほかの項目を選ばない")
        session.selection = 1
        session.setDeleted(true)
        session.selection = 1
        session.startEdit()
        let trash = session.draft!
        do {
            try trash.addAttachment(PendingAttachment(name: "空", data: Data(), parent: "A"), in: session.document!, at: time)
            fatalError("ゴミ箱の項目に追加できた")
        } catch VaultError.format {}
        session.dismissPresentedDraft()
        session.removeFromVault()
        require(session.document!.entries.map(\.uuid) == ["B"] && session.document!.attachments == 0, "項目と関連する添付をすべて消す")
        session.startEdit(new: .secureNote)
        session.draft!.title = "新しい親"
        session.readAttachment(source)
        try await settle()
        try session.apply(session.draft!)
        require(session.document!.linkedAttachments[session.selection!]?.first?.name == source.lastPathComponent, "項目を作るときに添付する")
        try await checkAttachmentLimits(session, source: source, time: time)
    }

    static func checkExportFailures(_ record: Data, vault: URL, in folder: URL) async throws {
        let manager = FileManager.default
        let dir = folder.appendingPathComponent("書き出しの試験", isDirectory: true)
        try manager.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: dir) }
        let existing = dir.appendingPathComponent("既存.txt")
        let alias = dir.appendingPathComponent("別名.txt")
        let original = Data("残す内容".utf8)
        try original.write(to: existing)
        require(Darwin.chmod(existing.path, 0o644) == 0, "既存のファイルの権限を設定する")
        func checkExisting(_ url: URL) async throws {
            let before = try Data(contentsOf: url)
            do { try await AttachmentFile.export(record, to: url); fatalError("既存のファイルを上書きした") }
            catch VaultError.exists {}
            require(try Data(contentsOf: url) == before, "書き出しを断ったあとも元の内容を保つ")
        }
        try await checkExisting(existing)
        try await checkExisting(vault)
        try manager.linkItem(at: existing, to: alias)
        try await checkExisting(alias)
        let mode = try manager.attributesOfItem(atPath: existing.path)[.posixPermissions] as? NSNumber
        require(try Data(contentsOf: existing) == original && mode?.intValue == 0o644, "別名からも内容と権限を変えない")

        for name in [".kagitaba.lock", ".Kagitaba.Lock", ".kagitaba-\(UUID().uuidString).partial"] {
            let reserved = dir.appendingPathComponent(name)
            do { try await AttachmentFile.export(record, to: reserved); fatalError("予約名で書き出した") }
            catch VaultError.reservedName {}
            require(!manager.fileExists(atPath: reserved.path), "保管庫がないフォルダでも予約名で作らない")
        }

        let output = dir.appendingPathComponent("途中.txt")
        do {
            try AttachmentFile.writeNewFile(at: output) { file in
                try file.write(contentsOf: Data([1]))
                throw POSIXError(.ENOSPC)
            }
            fatalError("書き出しの失敗を見落とした")
        } catch VaultError.write {}
        require(!manager.fileExists(atPath: output.path), "書きかけのファイルを消す")
        if geteuid() != 0 {
            let blocked = dir.appendingPathComponent("削除不可.txt")
            defer { Darwin.chmod(dir.path, 0o700) }
            do {
                try AttachmentFile.writeNewFile(at: blocked) { file in
                    try file.write(contentsOf: Data([1]))
                    require(Darwin.chmod(dir.path, 0o500) == 0, "書き出し先でファイルを削除できないようにする")
                    throw POSIXError(.ENOSPC)
                }
                fatalError("削除できないときに書き出しの失敗を見落とした")
            } catch VaultError.write {}
            require(try Data(contentsOf: blocked).isEmpty, "削除できなくても書きかけのファイルを空にする")
        }
        let moved = dir.appendingPathComponent("移動先.txt")
        do {
            try AttachmentFile.writeNewFile(at: output) { file in
                try file.write(contentsOf: Data([1]))
                try manager.moveItem(at: output, to: moved)
                try original.write(to: output)
                throw POSIXError(.ENOSPC)
            }
            fatalError("置き換え後の書き出しの失敗を見落とした")
        } catch VaultError.write {}
        require(try Data(contentsOf: moved).isEmpty, "書き出し中に移動したファイルにも平文を残さない")
        require(try Data(contentsOf: output) == original, "書き出し中に同じ名前に置き換わったファイルを消さない")

        let chmod = Process()
        chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
        chmod.arguments = ["+a", "everyone allow read,file_inherit", dir.path]
        try chmod.run()
        chmod.waitUntilExit()
        require(chmod.terminationStatus == 0, "新しいファイルに読み取りの許可を引き継ぐ ACL を設定する")
        let denied = dir.appendingPathComponent("読み取り許可.txt")
        do { try await AttachmentFile.export(record, to: denied); fatalError("読み取りの許可を引き継いだファイルに書き出した") }
        catch VaultError.attachmentACL {}
        require(try !manager.fileExists(atPath: denied.path) && Data(contentsOf: existing) == original, "ACL で断ったときは新しいファイルだけを消す")
    }

    @MainActor
    static func checkAttachmentLimits(_ session: VaultSession, source: URL, time: Date) async throws {
        let doc = session.document!, original = try doc.serialized()
        session.startEdit()
        let draft = session.draft!
        try Data(repeating: 255, count: 4 << 20).write(to: source)
        let full = try await AttachmentFile.read(source, parent: draft.uuid)
        require(try VaultCodec.transform(4, full.line).count == 4 << 20, "4 MiB の添付を受け付ける")
        try Data(repeating: 255, count: (4 << 20) + 1).write(to: source)
        do { _ = try await AttachmentFile.read(source, parent: draft.uuid); fatalError("4 MiB を超える添付を受け付けた") }
        catch VaultError.attachmentLimit {}
        let link = source.appendingPathExtension("link"), fifo = source.appendingPathExtension("fifo")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        require(mkfifo(fifo.path, 0o600) == 0, "FIFO を作る")
        defer { unlink(fifo.path); unlink(link.path) }
        for path in [link, fifo] {
            do { _ = try await AttachmentFile.read(path, parent: draft.uuid); fatalError("通常ファイルでない添付を受け付けた") }
            catch VaultError.unreadable {}
            do { try await AttachmentFile.export(full.line, to: path); fatalError("通常ファイルでない場所に書き出した") }
            catch VaultError.exists {}
        }
        // 同じ行を共有して、試験で 255 MiB 分のメモリを確保せずに合計を確かめる。
        for _ in 0..<47 { try draft.addAttachment(full, in: doc, at: time) }
        do { try draft.addAttachment(full, in: doc, at: time); fatalError("下書きにある分を含めて上限を超えた") }
        catch VaultError.attachmentCapacity {}
        draft.title = String(repeating: "a", count: 5 << 20)
        do { try session.apply(draft); fatalError("適用時に 255 MiB を超えた") }
        catch VaultError.attachmentCapacity {}
        require(try session.draft === draft && draft.addedAttachments.count == 47 && session.document!.serialized() == original, "容量を超えたら項目と添付を適用せず下書きを残す")
        session.dismissPresentedDraft()
    }
}
