import CryptoKit
import Darwin
import Foundation

extension RoundTrip {
    // 量子耐性の鍵を作り、一覧、控え、公開鍵のファイルの欠けと改変、署名用の鍵、貼り付けを確かめる。
    static func checkPostQuantumKeys(in root: URL) throws {
        let store = SharedKeyStore(root: root.appendingPathComponent("量子耐性の鍵", isDirectory: true))
        let pass = Data("量子耐性の鍵の架空の合言葉".utf8)
        let old = try store.create(.x25519, passphrase: pass).0
        let key = try store.create(.postQuantum, passphrase: pass).0
        require(old.kind == .x25519 && key.kind == .postQuantum && key.recipient.hasPrefix("age1pq1") && key.recipient.utf8.count == 1959, "鍵の種類と公開鍵の形")
        require(try Set(store.keys()) == [old, key] && store.unlistedFiles().isEmpty, "2つの種類の鍵を一覧に出す")
        require(store.fileURL(for: old).lastPathComponent == old.recipient + ".age", "X25519 の鍵のファイル名を変えない")
        require(store.fileURL(for: key).lastPathComponent == "pq-\(key.fingerprint).age", "量子耐性の鍵のファイル名")
        let text = String(decoding: try store.identity(of: key, passphrase: pass), as: UTF8.self)
        require(text.contains("\nAGE-SECRET-KEY-PQ-1") && text.contains("# public key: \(key.recipient)\n"), "鍵のファイルの中身")

        // 公開鍵のファイルが欠けるか、別の鍵のものに変わると、一覧に出さずに知らせる。読み込み直すと作り直す。
        let pub = store.directory.appendingPathComponent(key.fileStem + ".pub")
        var info = stat()
        require(lstat(pub.path, &info) == 0 && info.st_mode & 0o777 == 0o600, "公開鍵のファイルの権限")
        let file = try VaultFile.read(store.fileURL(for: key))
        let stranger = try SharedKeyStore(root: root.appendingPathComponent("量子耐性の別の人", isDirectory: true)).create(.postQuantum, passphrase: pass).0
        for broken in [nil, Data(), Data((stranger.recipient + "\n").utf8), Data(key.recipient.utf8)] as [Data?] {
            try FileManager.default.removeItem(at: pub)
            if let broken { try AttachmentFile.writeNewFile(at: pub) { try $0.write(contentsOf: broken) } }
            require(try store.keys() == [old] && store.unlistedFiles() == [key.fileStem + ".age"], "公開鍵のファイルが正しくない鍵を一覧に出さない")
            do { _ = try store.importFile(file, passphrase: Data("誤り".utf8)); fatalError("誤ったパスフレーズで読み込んだ") } catch VaultError.unlock {}
            require(try store.importFile(file, passphrase: pass).added && Set(store.keys()) == [old, key], "読み込み直して一覧に戻す")
            require(try VaultFile.read(store.fileURL(for: key)) == file, "鍵のファイルは書き換えない")
        }
        require(try !store.importFile(file, passphrase: pass).added, "一覧にある鍵は読み込み済みとする")

        // 控えには公開鍵のファイルが要らない。
        let copy = root.appendingPathComponent("量子耐性の鍵の控え.age")
        try store.exportCopy(of: key, to: copy, passphrase: pass)
        let moved = SharedKeyStore(root: root.appendingPathComponent("量子耐性の新しい Mac", isDirectory: true))
        require(try moved.importFile(VaultFile.read(copy), passphrase: pass).added && moved.keys() == [key], "控えだけで別の Mac に移す")

        // 署名用の鍵のファイルも短い名前にする。
        let signer = try SharedSigningStore.memory().create(key)
        let files = SharedSigningStore.files(root: store.root, available: { true }, generate: { (signer, Data([1])) }, restore: { _ in signer })
        require(try files.load(key) == nil && files.create(key).publicKey == signer.publicKey && files.load(key)?.publicKey == signer.publicKey,
                "量子耐性の鍵に署名用の鍵を作る")
        require(FileManager.default.fileExists(atPath: store.directory.appendingPathComponent(key.fileStem + ".signing").path), "署名用の鍵のファイル名")

        // 担当者が受け取る文字列。
        let member = key.memberString(name: "架空 花子", email: "hanako@example.org", signingKey: signer.publicKey)
        require(try SharedMemberInvitation.parse(member).recipient == key.recipient && SharedMemberInvitation.parse(key.recipient + "\n").recipient == key.recipient,
                "量子耐性の公開鍵を貼り付ける")
        let wrong = String(key.recipient.dropLast()) + (key.recipient.hasSuffix("q") ? "p" : "q")
        for bad in [wrong, String(key.recipient.dropLast()), key.recipient + "q"] {
            do { _ = try SharedMemberInvitation.parse(bad); fatalError("壊れた公開鍵を受け付けた") } catch SharedKeyError.recipient {}
        }
        do { _ = try SharedMemberInvitation.parse(text); fatalError("秘密鍵を受け付けた") } catch SharedKeyError.secret {}

        // 種類の見分け。age のヘッダーの先頭だけで決まる。
        let plain = Data("x".utf8)
        for (kind, recipient) in [(SharedKeyKind.x25519, old.recipient), (.postQuantum, key.recipient)] {
            let sealed = try VaultCodec.transform(7, plain, Data(recipient.utf8))
            require(SharedVault.kind(of: sealed.prefix(SharedVault.headLength)) == kind, "ヘッダーから種類を見分ける")
        }
        require(try SharedVault.kind(of: VaultCodec.transform(2, plain, pass)) == nil, "パスフレーズ方式は共有用の保管庫ではない")
        do { _ = try VaultCodec.transform(7, plain, Data("\(old.recipient)\n\(key.recipient)".utf8)); fatalError("種類の混ざった宛先で暗号化した") }
        catch VaultError.seal {}
        print("量子耐性の鍵の作成、一覧、控え、公開鍵のファイルの作り直し、貼り付けを確認しました。")
    }

    // X25519 の保管庫を、全員まとめて量子耐性の鍵に切り替える。編集者は A と B、閲覧者は C。
    @MainActor
    static func checkPostQuantumSwitch(in root: URL) async throws {
        struct Person {
            let keys: SharedKeyStore, signing: SharedSigningStore, old: SharedKey, new: SharedKey
        }
        let oldPass = "切り替える前の架空の合言葉", newPass = "切り替えたあとの架空の合言葉"
        func person(_ name: String) throws -> Person {
            let keys = SharedKeyStore(root: root.appendingPathComponent("切り替え \(name)", isDirectory: true)), signing = SharedSigningStore.memory()
            let person = try Person(keys: keys, signing: signing, old: keys.create(.x25519, passphrase: Data(oldPass.utf8)).0,
                                    new: keys.create(.postQuantum, passphrase: Data(newPass.utf8)).0)
            _ = try signing.create(person.old)
            _ = try signing.create(person.new)
            return person
        }
        let a = try person("A"), b = try person("B"), c = try person("C")
        func signingKey(_ person: Person, _ key: SharedKey) throws -> Data { try person.signing.load(key)!.publicKey }

        let folder = root.appendingPathComponent("切り替えの共有フォルダ", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = folder.appendingPathComponent("勉強会.age")
        let member = SharedMember(id: "A1", name: "架空の担当者", email: "", role: "editor", recipient: a.old.recipient)
        let first = try SharedVault(SharedVault.create(member: member, editorKey: signingKey(a, a.old), sign: a.signing.load(a.old)!.sign))
        var start = SharedRoster(first)
        let bID = start.add(name: "架空の副担当", email: "", recipient: b.old.recipient, signingKey: try signingKey(b, b.old))
        let cID = start.add(name: "架空の閲覧者", email: "", recipient: c.old.recipient)
        let item = Data((#"{"kind":"item","status":"recovered","id":"0123456789AB4DEF8123456789ABCDEF","vault_title":"勉強会のSNS","vault_category":"webforms.WebForm","details":{}}"# + "\n").utf8)
        let second = try first.appending(content: item, roster: start.validated(against: first, signerID: "A1", signerKey: signingKey(a, a.old)),
                                         signer: "A1", sign: a.signing.load(a.old)!.sign)
        try VaultCodec.transform(7, second, SharedVault.recipientList(SharedVault(second).members)).write(to: file)

        func settle(_ session: VaultSession) async throws { while session.busy { try await Task.sleep(for: .milliseconds(20)) } }
        func open(_ person: Person, _ pass: String, trust: SharedTrustStore = .memory()) async throws -> VaultSession {
            let session = VaultSession(sharedKeys: person.keys, sharedTrust: trust, sharedSigning: person.signing)
            session.selectFile(file)
            session.unlock(pass)
            try await settle(session)
            session.acceptTrust()
            return session
        }
        let trustB = SharedTrustStore.memory()
        let before = try await open(b, oldPass, trust: trustB)
        require(before.canModify && before.selectedKind == .x25519, "切り替える前は X25519 の鍵で開く: \(before.message ?? "")")
        let s = try await open(a, oldPass)
        // 切り替える前の世代をバックアップに残すため、1回保存しておく。
        s.selection = s.document?.entries.first?.id
        s.setDeleted(true)
        s.save(asCopy: false)
        try await settle(s)
        require(s.shared?.generation == 3 && !s.dirty, "切り替える前に保存する: \(s.message ?? "")")

        // ロックしたあとに同期された保管庫は、開けなかったときに種類を見分け直す（あとの確認で使う）。
        let stale = VaultSession(sharedKeys: c.keys, sharedTrust: .memory(), sharedSigning: c.signing)
        stale.selectFile(file)
        require(stale.selectedKind == .x25519, "選んだときの種類")

        // 担当者の新しい鍵は、シートを閉じる前に確かめる。
        s.beginSharedOperation(.members)
        require(s.keysForSwitching() == [a.new], "切り替え先には、署名用の鍵のある量子耐性の鍵だけを出す")
        do { _ = try await s.prepareSwitch(to: a.new, passphrase: oldPass); fatalError("誤ったパスフレーズを受け付けた") } catch SharedVaultError.wrongKeyPassphrase {}
        let unsigned = try a.keys.create(.postQuantum, passphrase: Data(newPass.utf8)).0
        do { _ = try await s.prepareSwitch(to: unsigned, passphrase: newPass); fatalError("署名用の鍵のない鍵を受け付けた") } catch SharedVaultError.noSigner {}
        let switching = try await s.prepareSwitch(to: a.new, passphrase: newPass)

        var roster = try require(s.rosterForEditing(), "名簿を編集用の形にする")
        roster.replaceRecipient(id: "A1", a.new.recipient)
        roster.setSigningKey(id: "A1", switching.signingKey)
        require(s.commitRoster(roster) == SharedVaultError.signerChanged.errorDescription, "切り替えの操作でなければ、自分の鍵を変えられない")
        require(s.commitRoster(roster, switching: switching) == SharedVaultError.mixedKinds.errorDescription && s.sharedOperation == .members,
                "全員の鍵がそろうまで保存しない")
        roster.replaceRecipient(id: bID, b.new.recipient)
        roster.setSigningKey(id: bID, try signingKey(b, b.new))
        roster.replaceRecipient(id: cID, c.new.recipient)
        // 切り替えと一緒に、メンバーや役割は変えられない。
        for change in [{ $0.remove(id: cID) }, { $0.setSigningKey(id: bID, nil) }] as [(inout SharedRoster) -> Void] {
            var changed = roster
            change(&changed)
            require(s.commitRoster(changed, switching: switching) == SharedVaultError.switchRoster.errorDescription, "切り替えでメンバーと役割を変えない")
        }
        // 本体を置き換える前に失敗したときは、ファイルも開いている世代も変えない。
        let untouched = try VaultFile.read(file)
        let unusable = VaultSession.SharedSwitch(key: a.new, passphrase: Data(oldPass.utf8), signingKey: switching.signingKey)
        require(s.commitRoster(roster, switching: unusable) == nil, "名簿は正しい")
        try await settle(s)
        require(try VaultFile.read(file) == untouched && s.shared?.generation == 3 && s.canModify && s.selectedKind == .x25519, "新しい鍵を開けなければ保存しない")
        s.message = nil
        s.beginSharedOperation(.members)
        require(s.commitRoster(roster, switching: switching) == nil, "切り替えを確定する")
        try await settle(s)
        require(s.shared?.generation == 4 && s.canModify && s.selectedKind == .postQuantum && s.message?.contains("量子耐性の鍵に切り替え") == true,
                "切り替えた世代を保存し、続けて編集できる: \(s.message ?? "")")
        require(try SharedVault.kind(of: VaultFile.read(file)) == .postQuantum, "量子耐性の鍵で暗号化する")

        // 切り替えたあとの保存は、新しい鍵で署名し、新しい鍵のパスフレーズで読み戻す。
        s.selection = s.document?.entries.first?.id
        s.setDeleted(false)
        s.save(asCopy: false)
        try await settle(s)
        require(s.shared?.generation == 5 && !s.dirty, "切り替えたあとに保存する: \(s.message ?? "")")

        // ほかのメンバーは、新しい鍵で役割どおりに開く。B の記録には、切り替える前の世代が残っている。
        let sb = try await open(b, newPass, trust: trustB)
        require(sb.canModify && sb.shared?.generation == 5, "副担当が新しい鍵で編集者として開く: \(sb.message ?? "")")
        let sc = try await open(c, newPass)
        require(sc.document != nil && !sc.canModify, "閲覧者が新しい鍵で開く: \(sc.message ?? "")")
        let late = try await open(c, oldPass)
        require(late.document == nil && late.message == SharedVaultError.noKey.errorDescription, "古い鍵では開けない")
        let onlyOld = Person(keys: SharedKeyStore(root: root.appendingPathComponent("切り替え 古い鍵だけ", isDirectory: true)), signing: .memory(), old: c.old, new: c.new)
        _ = try onlyOld.keys.importFile(VaultFile.read(c.keys.fileURL(for: c.old)), passphrase: Data(oldPass.utf8))
        let missing = try await open(onlyOld, oldPass)
        require(missing.message == SharedVaultError.noKeyOfKind(.postQuantum).errorDescription, "必要な鍵の種類を知らせる: \(missing.message ?? "")")
        stale.unlock(oldPass)
        try await settle(stale)
        require(stale.document == nil && stale.selectedKind == .postQuantum, "開けなかったときに種類を見分け直す")
        // 切り替える前に開いたままの Mac は、ロックすると鍵の種類を見分け直す。
        before.lock()
        require(before.selectedKind == .postQuantum, "ロックで種類を見分け直す")

        // 切り替える前のバックアップは、古い鍵を選ぶと取り込める。
        s.beginSharedOperation(.backups)
        let oldest = try require(s.sharedBackupNames().last, "バックアップがある")
        require(s.currentSharedKey == a.new && s.backupKeys.contains(a.old), "古い鍵を選べる")
        for old in [nil, (a.old, newPass), (a.new, newPass)] as [(key: SharedKey, passphrase: String)?] {
            s.loadBackup(oldest, old: old)
            try await settle(s)
            require(s.backupSource == nil && s.importProblem == SharedVaultError.backupKey.errorDescription, "違う鍵ではバックアップを開かない: \(s.importProblem ?? "")")
        }
        s.loadBackup(oldest, old: (a.old, oldPass))
        try await settle(s)
        let source = try require(s.backupSource, "古い鍵でバックアップを開く: \(s.importProblem ?? "")")
        require(source.keyKind == .x25519 && source.latest.generation == 2, "切り替える前の世代を取り込み元にする")
        s.importFromBackup([ImportSelection(itemRow: source.document.entries[0].id, attachmentRows: [])])
        try await settle(s)
        try await settle(s)
        require(try s.shared?.generation == 6 && s.document?.entries.count == 2 && SharedVault.kind(of: VaultFile.read(file)) == .postQuantum,
                "取り込んだ項目を量子耐性の鍵で保存する: \(s.message ?? "")")

        // X25519 に戻すことはできない。種類の混ざった名簿と、上限を超える名簿も拒む。
        let current = try SharedVault(VaultCodec.transform(8, VaultFile.read(file), a.keys.identity(of: a.new, passphrase: Data(newPass.utf8))))
        let mine = try signingKey(a, a.new)
        func problem(_ newKey: SharedKey? = nil, _ change: (inout SharedRoster) throws -> Void) rethrows -> SharedVaultError? {
            var draft = SharedRoster(current)
            try change(&draft)
            do { _ = try draft.validated(against: current, signerID: "A1", signerKey: mine, newKey: newKey); return nil } catch { return error as? SharedVaultError }
        }
        require(problem(a.new) { $0.replaceRecipient(id: "A1", a.new.recipient) } == .signerChanged, "切り替え済みの保管庫では、切り替えの操作を受け付けない")
        require(problem(a.old) { $0.replaceRecipient(id: "A1", a.old.recipient) } == .signerChanged, "担当者の鍵を X25519 に戻さない")
        require(problem { $0.replaceRecipient(id: cID, c.old.recipient) } == .mixedKinds, "種類の違う鍵を足さない")
        func grow(to count: Int) throws -> SharedVaultError? {
            try problem { draft in
                while draft.members.count < count {
                    let pair = try VaultCodec.transform(6, Data(), Data("pq".utf8))
                    draft.add(name: "架空", email: "", recipient: String(decoding: pair.split(separator: 0x0A)[1], as: UTF8.self))
                }
            }
        }
        require(try grow(to: 33) == nil && grow(to: 34) == .tooManyMembers, "33人まで保存できる")
        let crowd = try (0..<33).map { _ in try VaultCodec.transform(6, Data(), Data("pq".utf8)).split(separator: 0x0A) }
        let list = Data(crowd.map { $0[1] }.joined(separator: [0x0A]))
        require(try VaultCodec.transform(8, VaultCodec.transform(7, item, list), Data(crowd[32][0])) == item, "33人に宛てて暗号化し、最後の人の鍵で開く")

        // 編集者1人だけの保管庫も、新しい量子耐性の鍵で作って読める。種類の混ざった名簿のファイルは開かない。
        let solo = SharedMember(id: "S1", name: "架空", email: "", role: "editor", recipient: a.new.recipient)
        require(try SharedVault(SharedVault.create(member: solo, editorKey: mine, sign: a.signing.load(a.new)!.sign)).keyKind == .postQuantum, "量子耐性の鍵で保管庫を作る")
        let secret = P256.Signing.PrivateKey()
        var mixed = SharedFixture()
        let body = SharedFixture.body(members: [("A1", "editor", a.new.recipient), ("C1", "viewer", c.old.recipient)])
        try mixed.append(signer: "A1", key: secret, editors: [SharedFixture.editor("A1", secret)], body: body)
        do { _ = try SharedVault(mixed.file(body)); fatalError("種類の混ざった名簿を読み込んだ") } catch SharedVaultError.format {}
        try await checkSoleSwitch(in: root)
        print("量子耐性の鍵への切り替え、切り替えたあとの保存、古い鍵でのバックアップの取り込みを確認しました。")
    }

    // 編集者1人の保管庫の切り替え。公開鍵のファイルの欠けと、本体を置き換えたあとの失敗も確かめる。
    @MainActor
    private static func checkSoleSwitch(in root: URL) async throws {
        let oldPass = "1人で切り替える前の架空の合言葉", newPass = "1人で切り替えたあとの架空の合言葉"
        let keys = SharedKeyStore(root: root.appendingPathComponent("切り替え 1人", isDirectory: true)), signing = SharedSigningStore.memory()
        let old = try keys.create(.x25519, passphrase: Data(oldPass.utf8)).0, new = try keys.create(.postQuantum, passphrase: Data(newPass.utf8)).0
        let signer = try signing.create(old)
        _ = try signing.create(new)
        let file = root.appendingPathComponent("切り替えの共有フォルダ/1人.age")
        let member = SharedMember(id: "A1", name: "架空の担当者", email: "", role: "editor", recipient: old.recipient)
        try VaultCodec.transform(7, SharedVault.create(member: member, editorKey: signer.publicKey, sign: signer.sign), Data(old.recipient.utf8)).write(to: file)

        final class Flag: @unchecked Sendable { var fails = false }
        let flag = Flag(), memory = SharedTrustStore.memory()
        let trust = SharedTrustStore(load: memory.load, save: { id, record in
            if flag.fails { throw SharedVaultError.record }
            try memory.save(id, record)
        })
        let enrollments = FakeEnrollments(), biometrics = FakeBiometrics(), clock = Date(timeIntervalSince1970: 2_000_000_000)
        for (key, pass) in [(old, oldPass), (new, newPass)] {
            enrollments.records[EnrollmentTarget.sharedKey(key).account] = EnrolledPassphrase(passphrase: Data(pass.utf8), enteredAt: clock)
        }
        let s = VaultSession(biometrics: biometrics.gate, enrollments: enrollments.gate, now: { clock }, sharedKeys: keys, sharedTrust: trust, sharedSigning: signing)
        func settle() async throws { while s.busy { try await Task.sleep(for: .milliseconds(20)) } }
        func unlock(_ pass: String) async throws {
            s.unlock(pass)
            try await settle()
            s.acceptTrust()
        }
        func commit() async throws {
            s.message = nil
            s.beginSharedOperation(.members)
            let switching = try await s.prepareSwitch(to: new, passphrase: newPass)
            var roster = try require(s.rosterForEditing(), "名簿を編集用の形にする")
            roster.replaceRecipient(id: "A1", new.recipient)
            roster.setSigningKey(id: "A1", switching.signingKey)
            if pubMissing { try FileManager.default.removeItem(at: pub) }
            require(s.commitRoster(roster, switching: switching) == nil, "切り替えを確定する")
            try await settle()
        }
        let pub = keys.directory.appendingPathComponent(new.fileStem + ".pub")
        var pubMissing = true
        s.selectFile(file)
        require(s.sharedUnlockKeys == [old], "Touch ID の候補は保管庫と同じ種類の鍵だけ")
        try await unlock(oldPass)
        let before = try VaultFile.read(file)

        // 新しい鍵を選んだあとに公開鍵のファイルがなくなれば、次に開けなくなるので切り替えない。
        try await commit()
        require(try VaultFile.read(file) == before && s.message == SharedVaultError.unlistedKey.errorDescription && s.canModify, "一覧に出ない鍵には切り替えない: \(s.message ?? "")")
        require(try keys.importFile(VaultFile.read(keys.fileURL(for: new)), passphrase: Data(newPass.utf8)).added, "公開鍵のファイルを作り直す")
        pubMissing = false

        // 本体を置き換えたあとに記録を進められなければ、閉じて、新しい鍵で開き直してもらう。
        flag.fails = true
        try await commit()
        flag.fails = false
        require(s.document == nil && s.selectedKind == .postQuantum && s.message?.contains("新しい鍵のパスフレーズで開き直して") == true,
                "置き換えたあとの失敗では、古い鍵で編集を続けない: \(s.message ?? "")")
        require(s.sharedUnlockKeys == [new], "Touch ID の候補を新しい鍵に替える")
        try await unlock(newPass)
        require(s.canModify && s.shared?.generation == 2, "新しい鍵で開き直す: \(s.message ?? "")")
        s.startEdit(new: .login)
        s.draft?.title = "切り替えたあとの項目"
        try s.apply(s.draft!)
        s.save(asCopy: false)
        try await settle()
        require(s.shared?.generation == 3 && !s.dirty, "続けて保存する: \(s.message ?? "")")
    }
}
