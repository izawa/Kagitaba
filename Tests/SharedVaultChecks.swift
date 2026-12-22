import Foundation
import CryptoKit

/// 試験用に、架空の鍵で署名した共有用の保管庫の中身を組み立てる。署名の対象は docs/sharing.md の「署名の対象」のとおり。
struct SharedFixture {
    let vaultID = "B47C58B575E04CD18CB33756B3CFE671"
    var header: Data { Data("{\"kind\":\"header\",\"schema\":3,\"vault_id\":\"\(vaultID)\"}\n".utf8) }
    /// 世代ごとの revision と signature の行。
    var history: [Data] = []
    var digests: [String] = []

    static func editor(_ id: String, _ key: P256.Signing.PrivateKey) -> String {
        "{\"id\":\"\(id)\",\"key\":\"\(key.publicKey.x963Representation.base64EncodedString())\"}"
    }

    static func body(members: [(String, String, String)], items: [String] = []) -> Data {
        let list = members.map { "{\"id\":\"\($0.0)\",\"name\":\"架空の\($0.0)\",\"email\":\"\($0.0)@example.org\",\"role\":\"\($0.1)\",\"recipient\":\"\($0.2)\"}" }
        var text = "{\"kind\":\"roster\",\"nonce\":\"\(Data(repeating: 7, count: 32).base64EncodedString())\",\"members\":[\(list.joined(separator: ","))]}\n"
        for item in items { text += item + "\n" }
        return Data((text + "{\"kind\":\"summary\"}\n").utf8)
    }

    /// 世代を1つ足す。signer の鍵で署名する。editors はこの世代のあとに署名を認める編集者。
    /// previous を渡すと、直前の世代のハッシュの代わりに入れる（連なりの検査を試すため）。
    mutating func append(signer: String, key: P256.Signing.PrivateKey, editors: [String], body: Data, previous given: String? = nil) throws {
        let previous = given ?? digests.last.map { "\"\($0)\"" } ?? "null"
        let revision = Data(("{\"kind\":\"revision\",\"generation\":\(digests.count + 1),\"previous\":\(previous),\"signer\":\"\(signer)\","
            + "\"editors\":[\(editors.joined(separator: ","))],\"body_sha256\":\"\(SharedVault.hex(SHA256.hash(data: body)))\"}\n").utf8)
        let message = SharedVault.domain + header + revision
        let signature = try key.signature(for: message).rawRepresentation.base64EncodedString()
        history += [revision, Data("{\"kind\":\"signature\",\"value\":\"\(signature)\"}\n".utf8)]
        digests.append(SharedVault.hex(SHA256.hash(data: message)))
    }

    func file(_ body: Data) -> Data { history.reduce(header, +) + body }
}

extension RoundTrip {
    // 共有用の保管庫の、署名と世代の検証と、この Mac の記録との照らし合わせ。
    static func checkSharedVault() throws {
        let a = P256.Signing.PrivateKey(), b = P256.Signing.PrivateKey(), intruder = P256.Signing.PrivateKey()
        let ra = "age1" + String(repeating: "q", count: 58), rb = "age1" + String(repeating: "p", count: 58), rc = "age1" + String(repeating: "z", count: 58)
        let item = #"{"kind":"item","status":"recovered","id":"0123456789AB4DEF8123456789ABCDEF","vault_title":"勉強会のSNS","vault_category":"webforms.WebForm","details":{}}"#
        let body1 = SharedFixture.body(members: [("A1", "editor", ra), ("C1", "viewer", rc)], items: [item])
        var fixture = SharedFixture()
        try fixture.append(signer: "A1", key: a, editors: [SharedFixture.editor("A1", a)], body: body1)
        let first = fixture.file(body1)
        let vault1 = try SharedVault(first)
        require(vault1.latest.generation == 1 && vault1.members.count == 2 && vault1.document.entries.map(\.title) == ["勉強会のSNS"], "第1世代を開く")
        require(vault1.confirmation.hasPrefix("B47C58B5-第1世代-") && vault1.confirmation.split(separator: " ").count == 8, "確認用の文字列")

        // 第2世代で B1 を編集者に足す。A1 の署名で受け入れる。第3世代は B1 が署名し、A1 を外す。
        let body2 = SharedFixture.body(members: [("A1", "editor", ra), ("B1", "editor", rb), ("C1", "viewer", rc)], items: [item])
        try fixture.append(signer: "A1", key: a, editors: [SharedFixture.editor("A1", a), SharedFixture.editor("B1", b)], body: body2)
        let second = fixture.file(body2)
        let body3 = SharedFixture.body(members: [("B1", "editor", rb), ("C1", "viewer", rc)], items: [item, item])
        var third = fixture
        try third.append(signer: "B1", key: b, editors: [SharedFixture.editor("B1", b)], body: body3)
        let vault3 = try SharedVault(third.file(body3))
        require(vault3.latest.generation == 3 && vault3.document.entries.count == 2, "編集者の交代を受け入れる")

        func rejects(_ data: Data, _ expected: SharedVaultError, _ reason: String) {
            do { _ = try SharedVault(data); fatalError("拒まなかった: \(reason)") } catch let error as SharedVaultError {
                require(error == expected, "\(reason): \(error)")
            } catch { fatalError("\(reason): \(error)") }
        }
        // 外された編集者は署名できない。名簿にない鍵も署名できない。
        var removed = third
        try removed.append(signer: "A1", key: a, editors: [SharedFixture.editor("A1", a)], body: body1)
        rejects(removed.file(body1), .signature, "外した編集者の署名")
        var forged = fixture
        try forged.append(signer: "A1", key: intruder, editors: [SharedFixture.editor("A1", a)], body: body1)
        rejects(forged.file(body1), .signature, "名簿にない鍵の署名")
        // 署名する本人を、同じ世代で外すことはできない。
        var selfRemoval = fixture
        try selfRemoval.append(signer: "A1", key: a, editors: [SharedFixture.editor("B1", b)], body: body3)
        rejects(selfRemoval.file(body3), .format, "署名者が自分を外す")
        // 中身を書き換えると、最新の世代の body_sha256 と合わない。
        rejects(fixture.file(body1), .signature, "古い世代の中身と新しい世代の署名")
        var tampered = second
        tampered.replaceSubrange(tampered.count - 30..<tampered.count - 29, with: Data("X".utf8))
        rejects(tampered, .signature, "中身の書き換え")
        // 名簿の編集者と、最新の世代の editors が食い違う。
        let mismatch = SharedFixture.body(members: [("A1", "viewer", ra), ("C1", "viewer", rc)])
        var roleFixture = SharedFixture()
        try roleFixture.append(signer: "A1", key: a, editors: [SharedFixture.editor("A1", a)], body: mismatch)
        rejects(roleFixture.file(mismatch), .format, "名簿の役割と editors の食い違い")
        // 行の形。
        rejects(first + Data("x".utf8), .format, "summary の後ろのデータ")
        // summary の後ろの行も body_sha256 に含めて署名する。署名が正しくても、summary が最後の行でなければ拒む。
        let trailing = body1 + Data("{\"kind\":\"item\",\"status\":\"recovered\",\"id\":\"FEDCBA9876544DEF8123456789ABCDEF\",\"details\":{}}\n".utf8)
        var trailingFixture = SharedFixture()
        try trailingFixture.append(signer: "A1", key: a, editors: [SharedFixture.editor("A1", a)], body: trailing)
        rejects(trailingFixture.file(trailing), .format, "署名した summary の後ろの行")
        // 第2世代の signature だけを欠く（行の数は足りている）。
        rejects(fixture.header + fixture.history[0] + fixture.history[1] + fixture.history[2] + body2, .format, "署名の欠けた世代")
        // 世代番号は正しく、previous だけが直前の世代と合わない。
        var unchained = SharedFixture()
        try unchained.append(signer: "A1", key: a, editors: [SharedFixture.editor("A1", a)], body: body1)
        try unchained.append(signer: "A1", key: a, editors: [SharedFixture.editor("A1", a)], body: body1,
                             previous: "\"" + String(repeating: "0", count: 64) + "\"")
        rejects(unchained.file(body1), .format, "previous が直前の世代と合わない")
        // 名簿の公開鍵の形。
        let badRecipient = SharedFixture.body(members: [("A1", "editor", "age1" + String(repeating: "b", count: 58))])
        var badRecipientFixture = SharedFixture()
        try badRecipientFixture.append(signer: "A1", key: a, editors: [SharedFixture.editor("A1", a)], body: badRecipient)
        rejects(badRecipientFixture.file(badRecipient), .format, "Bech32 でない公開鍵")
        // 1Password から移した来歴を持つ項目と添付は置けない。
        for line in [#"{"kind":"item","status":"recovered","id":"0123456789AB4DEF8123456789ABCDEF","source_base64":"e30=","details":{}}"#,
                     #"{"kind":"attachment","id":"B","path":"a/b","candidate_base64":"YWJj"}"#] {
            let migrated = SharedFixture.body(members: [("A1", "editor", ra)], items: [line])
            var migratedFixture = SharedFixture()
            try migratedFixture.append(signer: "A1", key: a, editors: [SharedFixture.editor("A1", a)], body: migrated)
            rejects(migratedFixture.file(migrated), .format, "移した来歴: \(line)")
        }
        rejects(Data(String(decoding: first, as: UTF8.self).replacingOccurrences(of: "\n", with: "\r\n").utf8), .format, "CRLF")
        rejects(first.dropLast(), .format, "末尾の LF がない")
        rejects(fixture.header + body1, .format, "署名のない保管庫")
        let foreign = SharedFixture.body(members: [("A1", "editor", ra)], items: [#"{"kind":"keyset"}"#])
        var foreignFixture = SharedFixture()
        try foreignFixture.append(signer: "A1", key: a, editors: [SharedFixture.editor("A1", a)], body: foreign)
        rejects(foreignFixture.file(foreign), .format, "item と attachment 以外の行")
        // 世代の順番を入れ替えると、previous が合わない。
        rejects(fixture.header + fixture.history[2] + fixture.history[3] + fixture.history[0] + fixture.history[1] + body2, .format, "世代の順番")

        // この Mac の記録との照らし合わせ（docs/sharing.md の「信頼」の表）。
        let vault2 = try SharedVault(second)
        require(try vault2.evaluate(nil) == .firstOpen, "記録がなければ照らし合わせる")
        require(try vault2.evaluate(vault2.trustRecord()) == .accept(update: nil), "同じ世代")
        require(try vault3.evaluate(vault2.trustRecord()) == .accept(update: vault3.trustRecord()), "続きの世代は記録を進める")
        func refuses(_ vault: SharedVault, _ record: SharedTrustRecord, _ expected: SharedVaultError, _ reason: String) {
            do { _ = try vault.evaluate(record); fatalError("開いた: \(reason)") } catch let error as SharedVaultError {
                require(error == expected, "\(reason): \(error)")
            } catch { fatalError("\(reason): \(error)") }
        }
        refuses(vault2, vault3.trustRecord(), .rollback(file: 2, recorded: 3), "巻き戻し")
        // 同じ第2世代から、別の中身で保存した履歴。
        var branch = fixture
        branch.history.removeLast(2)
        branch.digests.removeLast()
        let otherBody = SharedFixture.body(members: [("A1", "editor", ra), ("C1", "viewer", rc)])
        try branch.append(signer: "A1", key: a, editors: [SharedFixture.editor("A1", a)], body: otherBody)
        let sibling = try SharedVault(branch.file(otherBody))
        refuses(sibling, vault2.trustRecord(), .conflict(generation: 2), "同じ世代の競合")
        refuses(vault3, sibling.trustRecord(), .otherHistory(generation: 2), "別の履歴")

        // 記録の置き場所。
        let store = SharedTrustStore.memory()
        require(try store.load(vault2.vaultID) == nil, "記録がない")
        try store.save(vault2.vaultID, vault2.trustRecord())
        require(try store.load(vault2.vaultID) == vault2.trustRecord(), "記録を読む")
        print("共有保管庫の署名と世代の検証、この Mac の記録との照らし合わせを確認しました。")
    }
}

extension RoundTrip {
    // 共有用の保管庫を、この Mac の鍵で開く。初めては照らし合わせを待ち、2回目からは記録と照らし合わせて開く。
    @MainActor
    static func checkSharedOpen(in root: URL) async throws {
        let pass = Data("鍵を守る架空の合言葉".utf8)
        let mine = SharedKeyStore(root: root.appendingPathComponent("共有を開く鍵", isDirectory: true))
        let key = try mine.create(.x25519, passphrase: pass).0
        let outsider = try SharedKeyStore(root: root.appendingPathComponent("名簿にない人の鍵", isDirectory: true)).create(.x25519, passphrase: pass).0
        let signer = P256.Signing.PrivateKey()
        let item = #"{"kind":"item","status":"recovered","id":"0123456789AB4DEF8123456789ABCDEF","vault_title":"勉強会のSNS","vault_category":"webforms.WebForm","details":{}}"#
        var fixture = SharedFixture()
        let body = SharedFixture.body(members: [("A1", "editor", outsider.recipient), ("C1", "viewer", key.recipient)], items: [item])
        try fixture.append(signer: "A1", key: signer, editors: [SharedFixture.editor("A1", signer)], body: body)
        let file = root.appendingPathComponent("共有の試験.age")
        try VaultCodec.transform(7, fixture.file(body), Data("\(outsider.recipient)\n\(key.recipient)".utf8)).write(to: file)

        let trust = SharedTrustStore.memory()
        let session = VaultSession(sharedKeys: mine, sharedTrust: trust)
        func settle() async throws { while session.busy { try await Task.sleep(for: .milliseconds(20)) } }
        session.selectFile(file)
        require(session.selectedShared, "共有用の保管庫と見分ける")
        session.unlock("誤り")
        try await settle()
        require(session.document == nil && session.message == SharedVaultError.noKey.errorDescription, "開ける鍵がない")

        session.unlock(String(decoding: pass, as: UTF8.self))
        try await settle()
        let expected = try SharedVault(fixture.file(body)).confirmation
        require(session.document == nil && session.pendingTrust?.confirmation == expected, "初めては照らし合わせを待つ")
        session.rejectTrust()
        let unrecorded = try trust.load(fixture.vaultID) == nil
        require(session.document == nil && session.pendingTrust == nil && unrecorded, "一致しなければ記録しない")

        // 照らし合わせのあいだに自動ロックが来たら、一致を押しても開かない。
        session.unlock(String(decoding: pass, as: UTF8.self))
        try await settle()
        require(session.pendingTrust != nil, "照らし合わせを待つ")
        session.requestAutoLock()
        session.acceptTrust()
        let stillUnrecorded = try trust.load(fixture.vaultID) == nil
        require(session.document == nil && session.pendingTrust == nil && stillUnrecorded, "自動ロックのあとは開かない")

        // 照らし合わせのあいだに、別の Kagitaba が新しい世代を記録した。古い世代で上書きせず、巻き戻しとして拒む。
        session.unlock(String(decoding: pass, as: UTF8.self))
        try await settle()
        var newer = fixture
        try newer.append(signer: "A1", key: signer, editors: [SharedFixture.editor("A1", signer)], body: body)
        let newerRecord = try SharedVault(newer.file(body)).trustRecord()
        try trust.save(fixture.vaultID, newerRecord)
        session.acceptTrust()
        let kept = try trust.load(fixture.vaultID) == newerRecord
        require(session.document == nil && session.message == SharedVaultError.rollback(file: 1, recorded: 2).errorDescription && kept,
                "古い世代で記録を上書きしない")
        session.message = nil
        try trust.save(fixture.vaultID, try SharedVault(fixture.file(body)).trustRecord())   // 以下の試験のために、第1世代の記録に戻す
        session.lock()
        session.unlock(String(decoding: pass, as: UTF8.self))
        try await settle()
        require(session.document?.entries.count == 1 && session.shared?.generation == 1 && !session.canModify, "閲覧のみで開く")
        require(try trust.load(fixture.vaultID)?.generation == 1, "開いた世代を記録する")

        // 2回目は確かめずに開く。ロックすると共有の状態も消える。
        session.lock()
        require(session.shared == nil && session.canModify, "ロックで共有の状態を消す")
        session.unlock(String(decoding: pass, as: UTF8.self))
        try await settle()
        require(session.pendingTrust == nil && session.shared?.generation == 1, "記録した世代は確かめずに開く")

        // 記録と食い違う同じ世代は開かない。
        session.lock()
        let other = SharedFixture.body(members: [("A1", "editor", outsider.recipient), ("C1", "viewer", key.recipient)])
        var forked = SharedFixture()
        try forked.append(signer: "A1", key: signer, editors: [SharedFixture.editor("A1", signer)], body: other)
        try VaultCodec.transform(7, forked.file(other), Data(key.recipient.utf8)).write(to: file)
        session.unlock(String(decoding: pass, as: UTF8.self))
        try await settle()
        require(session.document == nil && session.pendingTrust?.reason == SharedVaultError.conflict(generation: 1).errorDescription
                && session.pendingTrust?.aligned == false, "同じ世代の別の中身は、担当者と照らし合わせ直すまで開かない")
        session.rejectTrust()

        // 名簿にない鍵で開けても、開かない。
        let stray = SharedFixture.body(members: [("A1", "editor", outsider.recipient)])
        var strayFixture = SharedFixture()
        try strayFixture.append(signer: "A1", key: signer, editors: [SharedFixture.editor("A1", signer)], body: stray)
        try VaultCodec.transform(7, strayFixture.file(stray), Data(key.recipient.utf8)).write(to: file)
        session.unlock(String(decoding: pass, as: UTF8.self))
        try await settle()
        require(session.document == nil && session.message == SharedVaultError.notMember.errorDescription, "名簿にない鍵では開かない")
    }
}

extension RoundTrip {
    // 次の世代と第1世代を組み立て、検証を通ることと、過去の署名済みの行を変えないことを確かめる。
    static func checkSharedBuild() throws {
        let a = P256.Signing.PrivateKey(), b = P256.Signing.PrivateKey()
        let sign = { (key: P256.Signing.PrivateKey) in { (message: Data) throws -> Data in try key.signature(for: message).rawRepresentation } }
        let ra = "age1" + String(repeating: "q", count: 58), rb = "age1" + String(repeating: "p", count: 58)
        let me = SharedMember(id: "0123456789AB4DEF8123456789ABCDEF", name: "架空の担当者", email: "a@example.org", role: "editor", recipient: ra)
        let first = try SharedVault(try SharedVault.create(member: me, editorKey: a.publicKey.x963Representation, sign: sign(a)))
        require(first.latest.generation == 1 && first.members == [me] && first.document.entries.isEmpty
                && first.latest.editors == [SharedEditor(id: me.id, key: a.publicKey.x963Representation.base64EncodedString())], "第1世代を作る")
        require(String(decoding: first.signedLines, as: UTF8.self).contains("\"previous\":null"), "第1世代の previous は null")
        let other = try SharedVault(try SharedVault.create(member: me, editorKey: a.publicKey.x963Representation, sign: sign(a)))
        require(other.vaultID != first.vaultID, "保管庫 ID は作るたびに変わる")

        // 項目を足して第2世代、第3世代を保存する。過去の行はバイト単位で同じで、nonce は毎回変わる。
        var doc = first.document
        let row = try doc.add(.login, at: Date(timeIntervalSince1970: 1_800_000_000))
        try doc.change(row, .init(title: "勉強会のSNS"), at: Date(timeIntervalSince1970: 1_800_000_000))
        let second = try SharedVault(try first.appending(content: doc.sharedContent(), signer: me.id, sign: sign(a)))
        require(second.latest.generation == 2 && second.revisions[0] == first.revisions[0] && second.document.entries.map(\.title) == ["勉強会のSNS"],
                "第2世代を足す")
        require(second.signedLines.starts(with: first.signedLines) && second.headerLine == first.headerLine, "過去の行を変えない")
        let third = try SharedVault(try second.appending(content: second.document.sharedContent(), signer: me.id, sign: sign(a)))
        require(third.latest.generation == 3 && third.latest.digest != second.latest.digest, "中身が同じでも nonce で世代のハッシュが変わる")
        require(try third.evaluate(second.trustRecord()) == .accept(update: third.trustRecord()), "続きの世代として受け入れる")
        // 編集者でない鍵で署名すると、検証を通らない。
        do { _ = try SharedVault(try second.appending(content: Data(), signer: me.id, sign: sign(b))); fatalError("ほかの鍵の署名を受け入れた") }
        catch SharedVaultError.signature {}
        _ = rb

        // 記録を開いた履歴に合わせてよいか。A が第2、3世代を自分で署名し、別の履歴の第2世代は捨てる世代に入らない。
        let key = a.publicKey.x963Representation.base64EncodedString()
        let record = third.savedTrustRecord(localKey: key, previous: second.savedTrustRecord(localKey: key, previous: first.trustRecord(localKey: key),
                                                                                             from: first), from: second)
        require(record.lastOther == nil && record.firstDigest == first.revisions[0].digest, "自分だけが署名した履歴の記録")
        let branch = try SharedVault(try first.appending(content: Data(), signer: me.id, sign: sign(a)))
        require(branch.canAlign(record, localKey: key), "自分の署名だけを捨てるなら合わせられる")
        require(!branch.canAlign(record, localKey: b.publicKey.x963Representation.base64EncodedString()), "ほかの鍵では合わせられない")
        require(!other.canAlign(record, localKey: key), "第1世代が違う履歴には合わせられない")
        var foreign = record
        foreign.lastOther = .init(generation: 2, digest: second.latest.digest)
        require(!branch.canAlign(foreign, localKey: key), "ほかの人の署名を捨てるなら合わせられない")
    }
}
