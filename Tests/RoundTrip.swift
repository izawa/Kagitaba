import Foundation
import CryptoKit
import Darwin

@main struct RoundTrip {
    static func require(_ condition: Bool, _ reason: String) {
        if !condition { fatalError(reason) }
    }

    static func main() async throws {
        try await checkAttachments()
        checkPasswordGenerator()
        try checkRescueRecords()
        try checkSchema1Sidecars()
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/tests/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try await checkAttachmentEditing(in: root)
        let pass = Data("架空の合言葉".utf8)
        let row = #"{"kind":"item","status":"recovered","id":"duplicate","source_base64":"eyJ0aXRsZSI6IkRlbW8ifQ==","future":98765432109876543210,"details":{"fields":[{"name":"login","value":"before","unknown":9007199254740993}],"notesPlain":"試験","extra":99999999999999999999}}"#
        let attachment = #"{"kind":"attachment","candidate_base64":"YWJj","parent_candidate":"duplicate"}"#
        let summary = #"{"kind":"summary","summary":{"items_recovered":2}}"#
        let header = #"{"kind":"header","schema":2}"#
        let fixture = [header, row, row, attachment, #"{"kind":"future","schema":"v3","raw":1e47}"#, summary].joined(separator: "\n")+"\n"
        let original = try VaultCodec.transform(2, Data(fixture.utf8), pass)
        try await checkPassphraseChange(at: root.appendingPathComponent("変更試験.age"), original: original, password: String(decoding: pass, as: UTF8.self))
        try await checkClipboard()
        try await checkAutoLock(at: root.appendingPathComponent("自動ロック試験.age"), original: original, password: String(decoding: pass, as: UTF8.self))
        try checkRemovalAndSearch()
        try checkItemTemplates()
        checkLoginOrigin()
        try checkLoginCandidates()
        checkDraftWebsite()
        try checkLoginOrigins()
        try await checkBrowserApproval(at: root.appendingPathComponent("ブラウザ試験.age"), password: String(decoding: pass, as: UTF8.self))
        try await checkBrowserAutoOpen(at: root.appendingPathComponent("ブラウザの自動で開く試験.age"), password: String(decoding: pass, as: UTF8.self))
        try await checkBrowserOpening(at: root.appendingPathComponent("ブラウザの開いている途中の試験.age"), password: String(decoding: pass, as: UTF8.self))
        try await checkDefaultVault(at: root.appendingPathComponent("既定の保管庫の試験.age"), password: String(decoding: pass, as: UTF8.self))
        try checkFrames()
        try await checkBrowserLink(at: root.appendingPathComponent("ソケット試験.age"), password: String(decoding: pass, as: UTF8.self))
        try await checkTemplateSession(at: root.appendingPathComponent("種類の試験.age"), original: original, password: String(decoding: pass, as: UTF8.self))
        try checkEnrollmentCrypto()
        try await checkSharedKeyEnrollment(in: root)
        try await checkBiometricUnlock(in: root, original: original, password: String(decoding: pass, as: UTF8.self))
        try await checkBiometricResume(at: root.appendingPathComponent("指紋試験.age"), original: original, password: String(decoding: pass, as: UTF8.self))
        try await checkCreateVault(in: root)
        try checkSharedKeys(in: root)
        try checkPostQuantumKeys(in: root)
        try checkSharedSigning(in: root)
        try checkSharedVault()
        try checkSharedBuild()
        try checkSharedRoster()
        try checkSharedStorage(in: root)
        try checkSharedImport(in: root)
        try await checkSharedOpen(in: root)
        try checkSharedAlign()
        try await checkSharedSave(in: root)
        try await checkSharedChange(in: root)
        try await checkPostQuantumSwitch(in: root)
        try await checkSharedFifth(in: root)
        try checkReadOnlyVault(at: root.appendingPathComponent("閲覧のみ.age"))
        try await checkBackups(in: root)
        try await checkOrder(in: root)
        try await checkAppUpdate(in: root.appendingPathComponent("更新試験", isDirectory: true))
        let file = root.appendingPathComponent("任意の名前.age")
        try VaultFile.write(original, to: file, expected: nil)
        let plain = try VaultCodec.transform(1, VaultFile.read(file), pass)
        var doc = try VaultDocument(plain)
        require(doc.entries.count == 2 && doc.attachments == 1 && doc.entries[0].title == "Demo", "読込")
        let first = doc.entries[0].id
        let field = VaultField.read(try doc.details(first))[0]
        try doc.change(first, .init(fields: [.init(path: field.path, value: "変更済み")], title: "更新", website: "https://example.invalid", deleted: true))
        let new = try doc.add()
        try doc.change(new, .init(title: "追加"))
        do { try doc.change(first, .init(details: "[]")); fatalError("配列を受理") }
        catch VaultError.invalidDetails {}
        let unicode = VaultField(path: ["p"], label: "", original: "é", value: "e\u{301}")
        require(unicode.changed, "文字列のバイト差")
        let mixed = VaultField.read(#"{"fields":[null,{"name":"p","value":"ok"}]}"#)
        require(mixed.first?.path == ["fields","1","value"], "混在する配列")
        var duplicate = doc
        try duplicate.change(first,.init(details: #"{"notesPlain":"x","other":1,"other":2}"#))
        do { try duplicate.change(first,.init(fields:[.init(path:["notesPlain"], value:"y")]))
            fatalError("重複キーを消失")
        } catch VaultError.duplicate {}
        let next = try VaultCodec.transform(2, doc.serialized(), pass)
        try VaultFile.write(next, to: file, expected: SHA256.hash(data: original))
        let saved = try VaultCodec.transform(1, VaultFile.read(file), pass)
        let reopened = try VaultDocument(saved)
        require(reopened.entries.count == 3 && reopened.entries[0].deleted && reopened.entries[0].title == "更新" && reopened.entries[0].website == "https://example.invalid", "再読込")
        let lines = String(decoding: saved, as: UTF8.self).components(separatedBy: "\n")
        require(lines[2] == row && lines[3] == attachment && lines.contains(summary) && lines.contains(#"{"kind":"future","schema":"v3","raw":1e47}"#), "元レコード")
        for value in ["9007199254740993", "99999999999999999999", "98765432109876543210", "変更済み"] {
            require(lines[1].contains(value), "精度または値を喪失")
        }
        do { try VaultFile.write(original, to: file, expected: SHA256.hash(data: original)); fatalError("競合を上書き") }
        catch VaultError.conflict {}
        do { try VaultFile.write(original, to: file, expected: nil); fatalError("別名保存時の上書き") }
        catch VaultError.exists {}
        require(try VaultFile.read(file) == next, "競合後の内容")
        // 別の Kagitaba が保存中の状態を、同じフォルダのロックファイルのロックを保持して再現する。
        let lockFile = root.appendingPathComponent(".kagitaba.lock")
        let lockInfo = try FileManager.default.attributesOfItem(atPath: lockFile.path)
        require((lockInfo[.posixPermissions] as? NSNumber)?.intValue == 0o600 && (lockInfo[.size] as? NSNumber)?.intValue == 0, "ロックファイルの権限と大きさ")
        let holder = open(lockFile.path, O_RDONLY | O_CLOEXEC)
        require(holder >= 0 && flock(holder, LOCK_EX | LOCK_NB) == 0, "ロックの取得")
        do { try VaultFile.write(original, to: file, expected: SHA256.hash(data: next)); fatalError("保存中のロックを無視") }
        catch VaultError.busy {}
        close(holder)
        require(try VaultFile.read(file) == next, "ロック中の内容")
        // フォルダそのもののロック（ほかのアカウントでも握れる）では、保存を妨げられない。
        let folderHolder = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        require(folderHolder >= 0 && flock(folderHolder, LOCK_EX | LOCK_NB) == 0, "フォルダのロックの取得")
        try VaultFile.write(next, to: file, expected: SHA256.hash(data: next))
        close(folderHolder)
        // ロックファイルが、ほかの利用者に権限があるもの、ほかの名前があるもの、空でないものなら保存しない。
        chmod(lockFile.path, 0o644)
        do { try VaultFile.write(next, to: file, expected: SHA256.hash(data: next)); fatalError("ほかの利用者が読めるロックファイルで保存") } catch VaultError.write {}
        chmod(lockFile.path, 0o600)
        let alias = root.appendingPathComponent("ロックファイルの別名")
        try FileManager.default.linkItem(at: lockFile, to: alias)
        do { try VaultFile.write(next, to: file, expected: SHA256.hash(data: next)); fatalError("別名のあるロックファイルで保存") } catch VaultError.write {}
        try FileManager.default.removeItem(at: alias)
        try Data("中身".utf8).write(to: lockFile)
        do { try VaultFile.write(next, to: file, expected: SHA256.hash(data: next)); fatalError("空でないロックファイルで保存") } catch VaultError.write {}
        try FileManager.default.removeItem(at: lockFile)
        // ACL は、許可の項目があれば認めず、拒否だけなら認める（ホームのフォルダの既定は拒否だけ）。
        func acl(_ path: String, _ rule: String, remove: Bool = false) throws {
            let chmod = Process()
            chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
            chmod.arguments = [remove ? "-N" : "+a", rule, path].filter { !$0.isEmpty }
            try chmod.run()
            chmod.waitUntilExit()
            require(chmod.terminationStatus == 0, "ACL の設定")
        }
        try VaultFile.write(next, to: file, expected: SHA256.hash(data: next))   // ロックファイルを作り直す
        try acl(lockFile.path, "everyone deny delete")
        try VaultFile.write(next, to: file, expected: SHA256.hash(data: next))
        try acl(lockFile.path, "everyone allow read")
        do { try VaultFile.write(next, to: file, expected: SHA256.hash(data: next)); fatalError("許可の ACL があるロックファイルで保存") } catch VaultError.write {}
        try acl(lockFile.path, "", remove: true)
        try acl(root.path, "everyone deny delete")
        try VaultFile.write(next, to: file, expected: SHA256.hash(data: next))
        try acl(root.path, "everyone allow add_file")
        do { try VaultFile.write(next, to: file, expected: SHA256.hash(data: next)); fatalError("許可の ACL があるフォルダで保存") } catch VaultError.write {}
        try acl(root.path, "", remove: true)
        // ロックファイルの名前（大文字と小文字は区別しない）は、保管庫の保存先に使えない。
        do { try VaultFile.write(next, to: root.appendingPathComponent(".Kagitaba.Lock"), expected: nil); fatalError("ロックファイルの名前で保存") } catch VaultError.reservedName {}
        require(try VaultFile.read(file) == next, "ロックファイルを確かめたあとの内容")
        do { _ = try VaultCodec.transform(1, next, Data("誤り".utf8)); fatalError("認証") } catch VaultError.unlock {}
        var tampered = next
        tampered[tampered.count-1] ^= 1
        do { _ = try VaultCodec.transform(1, tampered, pass); fatalError("破損") } catch VaultError.unlock {}
        let legacy = fixture.replacingOccurrences(of: #""schema":2"#, with: #""schema":1"#)
        require((try VaultDocument(Data(legacy.utf8))).entries.count == 2, "旧スキーマ")
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        require((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600, "出力権限")
        if CommandLine.arguments.count >= 3 {
            try checkAgileDumpOutput(URL(fileURLWithPath: CommandLine.arguments[1]), saveTo: URL(fileURLWithPath: CommandLine.arguments[2]))
        }
        if CommandLine.arguments.count == 4 {
            try await checkManualFixture(URL(fileURLWithPath: CommandLine.arguments[3]))
        }
        print("読み書き、旧スキーマ、添付、未知フィールド、数値精度、破損、保存競合、出力権限、バックアップの世代を確認しました。")
    }
}

extension RoundTrip {
    @MainActor
    static func checkPassphraseChange(at file: URL, original: Data, password: String) async throws {
        let session = VaultSession()
        func waitForSaveOrUnlock(_ session: VaultSession) async throws {
            while session.busy { try await Task.sleep(for: .milliseconds(20)) }
        }

        let replacement = "新しい架空の合言葉"
        try VaultFile.write(original, to: file, expected: nil)
        session.selectFile(file)
        session.beginPassphraseChange()
        session.changePassphrase(replacement, confirmation: replacement)
        require(!session.changingPassphrase && !session.busy, "ロック中に変更を開始")
        session.unlock(password)
        try await waitForSaveOrUnlock(session)
        require(session.selection == nil, "開いた直後に項目を選んだ")
        require(session.canChangePassphrase, "解除後に変更できない")
        session.beginPassphraseChange()
        for (candidate, confirmation) in [("", ""), (password, password), ("é", "e\u{301}"), ("片方", "他方")] {
            session.changePassphrase(candidate, confirmation: confirmation)
            require(session.changingPassphrase && !session.busy, "無効な入力を受理")
        }
        session.cancelPassphraseChange()
        require(try VaultFile.read(file) == original, "キャンセル時に書き込み")

        session.selectFirstItem()
        session.startEdit()
        guard let draft = session.draft else { fatalError("編集開始") }
        session.beginPassphraseChange()
        require(!session.changingPassphrase, "項目の編集中に変更を開始")
        draft.title = "未保存の編集"
        try session.apply(draft)
        let expectedPlain = try session.document!.serialized()

        // 他のセッションが同じ内容を保存しても、暗号文の変更を検出する。
        let priorKey = Data(password.utf8)
        let other = try VaultCodec.transform(2, VaultCodec.transform(1, original, priorKey), priorKey)
        try VaultFile.write(other, to: file, expected: SHA256.hash(data: original))
        session.beginPassphraseChange()
        session.changePassphrase(replacement, confirmation: replacement)
        try await waitForSaveOrUnlock(session)
        require(session.message == VaultError.conflict.errorDescription && session.dirty, "競合時の編集保持")
        require(try VaultFile.read(file) == other, "競合した保存先を上書き")

        // 試験開始時の版に戻し、通常保存が従来のパスフレーズを使うことを確かめる。
        try VaultFile.write(original, to: file, expected: SHA256.hash(data: other))
        session.save(asCopy: false)
        try await waitForSaveOrUnlock(session)
        require(try VaultCodec.transform(1, VaultFile.read(file), priorKey) == expectedPlain, "変更失敗後の通常保存")
        session.startEdit()
        guard let nextDraft = session.draft else { fatalError("再編集開始") }
        nextDraft.title = "変更時に保存"
        try session.apply(nextDraft)
        let pending = try session.document!.serialized()
        session.beginPassphraseChange()
        session.changePassphrase(replacement, confirmation: replacement)
        session.lock()
        require(session.busy && session.document != nil, "変更中のロック")
        try await waitForSaveOrUnlock(session)
        let changed = try VaultFile.read(file)
        require(!session.dirty && session.canChangePassphrase, "変更後の状態")
        let newKey = Data(replacement.utf8)
        require(try VaultCodec.transform(1, changed, newKey) == pending, "編集・添付を含む全レコードの保持")
        do {
            _ = try VaultCodec.transform(1, changed, priorKey)
            fatalError("変更後も旧パスフレーズで解除できた")
        } catch VaultError.unlock {}
        session.startEdit()
        guard let finalDraft = session.draft else { fatalError("変更後の編集開始") }
        finalDraft.title = "変更後の通常保存"
        try session.apply(finalDraft)
        session.save(asCopy: false)
        try await waitForSaveOrUnlock(session)
        session.lock()
        session.unlock(replacement)
        try await waitForSaveOrUnlock(session)
        require(session.document?.entries.first { $0.id == finalDraft.row }?.title == "変更後の通常保存", "新しいパスフレーズで再読込")
        session.lock()

        // ファイルを実際に置換し、ディレクトリ同期だけが失敗した場合の戻り値を再現する。
        let durability = VaultSession(writeArchive: { data, target, expected, purge in
            _ = try VaultFile.write(data, to: target, expected: expected, purgeBackups: purge)
            return VaultFile.Outcome(synced: false)
        })
        let finalPassword = "同期失敗試験の合言葉"
        durability.selectFile(file)
        durability.unlock(replacement)
        try await waitForSaveOrUnlock(durability)
        durability.beginPassphraseChange()
        durability.changePassphrase(finalPassword, confirmation: finalPassword)
        try await waitForSaveOrUnlock(durability)
        require(durability.dirty && durability.message?.contains("ディスクとの同期に失敗") == true, "置換後の同期警告")
        durability.selectFirstItem()
        durability.startEdit()
        guard let retryDraft = durability.draft else { fatalError("同期警告後の編集開始") }
        retryDraft.title = "同期警告後の編集"
        try durability.apply(retryDraft)
        durability.save(asCopy: false)
        try await waitForSaveOrUnlock(durability)
        let afterRetry = try VaultCodec.transform(1, VaultFile.read(file), Data(finalPassword.utf8))
        require(try VaultDocument(afterRetry).entries.first?.title == "同期警告後の編集", "同期警告後の鍵と保存先の版")
    }
}

extension RoundTrip {
    // AgileDump が合成データから書き出した保管庫を開き、編集して別名で保存し、開き直す。
    // パスフレーズは cmd/agiledump/main_test.go の archivePass と同じ値にする。
    static func checkAgileDumpOutput(_ input: URL, saveTo output: URL) throws {
        let password = Data("架空の出力専用パスフレーズ".utf8)
        let plain = try VaultCodec.transform(1, VaultFile.read(input), password)
        var doc = try VaultDocument(plain)
        require(doc.entries.count == 6 && doc.attachments == 1, "AgileDump の出力の項目数と添付数")
        require(doc.entries.filter(\.deleted).count == 1, "AgileDump の出力のゴミ箱")
        guard let first = doc.entries.first, let attachment = doc.linkedAttachments[first.id]?.first, attachment.hasCandidate,
              doc.previewRecord(attachment, for: first) != nil else { fatalError("AgileDump の出力の添付の関連付け") }
        try checkPersonalImport(from: doc, original: first, candidate: attachment)
        try doc.change(first.id, .init(title: "試験後の項目"))
        try VaultFile.write(VaultCodec.transform(2, doc.serialized(), password), to: output, expected: nil)
        let reopened = try VaultDocument(VaultCodec.transform(1, VaultFile.read(output), password))
        require(reopened.entries.count == 6 && reopened.entries[0].title == "試験後の項目", "保存後の再読込")
        let before = plain.split(separator: 10), after = try reopened.serialized().split(separator: 10)
        require(before.count == after.count && zip(before, after).filter { $0 != $1 }.count == 1, "編集した行以外の保持")
        print("AgileDump の出力を開き、編集して保存できることを確認しました。")
    }
}

extension VaultSession {
    /// 保管庫を開いた直後は項目を選ばないので、項目を使う試験では、先に「項目」の先頭を選ぶ。
    func selectFirstItem() { selection = document?.entries.first(where: { $0.shelf == .items })?.id }
}
