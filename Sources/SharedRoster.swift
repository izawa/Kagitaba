import Foundation

/// 編集中の名簿。署名用の公開鍵を持つ人を編集者とする。
struct SharedRoster: Equatable, Sendable {
    struct Member: Identifiable, Equatable, Sendable {
        let id: String
        var name, email, recipient: String
        var signingKey: Data?
        var isEditor: Bool { signingKey != nil }
    }

    var members: [Member]
    private let originalDigest: String
    private let reservedIDs: Set<String>

    init(_ vault: SharedVault) {
        originalDigest = vault.latest.digest
        var ids = Set(vault.members.map(\.id))
        for revision in vault.revisions { ids.formUnion(revision.editors.map(\.id)) }
        reservedIDs = ids
        let keys = Dictionary(uniqueKeysWithValues: vault.latest.editors.map { ($0.id, $0.key) })
        members = vault.members.map { member in
            Member(id: member.id, name: member.name, email: member.email, recipient: member.recipient,
                   signingKey: keys[member.id].flatMap { Data(base64Encoded: $0) })
        }
    }

    @discardableResult
    mutating func add(name: String, email: String, recipient: String, signingKey: Data? = nil) -> String {
        var id = VaultDocument.makeID()
        while reservedIDs.contains(id) || members.contains(where: { $0.id == id }) { id = VaultDocument.makeID() }
        members.append(Member(id: id, name: name, email: email, recipient: recipient, signingKey: signingKey))
        return id
    }

    mutating func remove(id: String) {
        members.removeAll { $0.id == id }
    }

    mutating func setSigningKey(id: String, _ key: Data?) {
        if let index = members.firstIndex(where: { $0.id == id }) { members[index].signingKey = key }
    }

    mutating func replaceRecipient(id: String, _ recipient: String) {
        if let index = members.firstIndex(where: { $0.id == id }) { members[index].recipient = recipient }
    }

    /// メンバーの ID と、編集者かどうか。
    var roles: [String: Bool] { Dictionary(members.map { ($0.id, $0.isEditor) }, uniquingKeysWith: { first, _ in first }) }

    /// original の名簿で認めていた権限のうち、この名簿で取り消すもの。
    /// ほかの編集者が同期の前に古い名簿で保存すると、取り消しが効かないファイルができる（docs/sharing.md の「保存と競合」）。
    struct Revocation: Equatable {
        /// 外したメンバーか、古い復号用の鍵で、新しく保存した内容を読める。
        var reading = false
        /// 外した編集者の鍵か、取り消した署名用の鍵で、保存できる。
        var signing = false
        var isEmpty: Bool { !reading && !signing }
    }

    func revocation(from original: SharedRoster) -> Revocation {
        var result = Revocation()
        for old in original.members {
            let new = members.first { $0.id == old.id }
            if new?.recipient != old.recipient { result.reading = true }
            if let key = old.signingKey, new?.signingKey != key { result.signing = true }
        }
        return result
    }

    /// 確定の前に、ほかの編集者に保存を止めてもらう必要があるか。権限を取り消すときだけ求める。
    /// 足すときや編集者にするときは、古い名簿で保存されても、足した人が開けないか編集できないだけで済む。
    func needsSavePause(from original: SharedRoster, me: String) -> Bool {
        original.members.contains { $0.isEditor && $0.id != me } && !revocation(from: original).isEmpty
    }

    /// 名簿を確かめる。署名する人は、自分の復号用の公開鍵を変えられない（保存のあとの読み戻しに、開いた鍵を使うため）。
    /// X25519 の保管庫を量子耐性の鍵に切り替えるときだけ、newKey に渡した自分の新しい鍵に変えられる。
    func validated(against vault: SharedVault, signerID: String, signerKey: Data, newKey: SharedKey? = nil) throws -> ValidatedRoster {
        guard originalDigest == vault.latest.digest else { throw SharedVaultError.rosterChanged }
        guard !members.isEmpty, members.contains(where: \.isEditor) else { throw SharedVaultError.noEditors }
        guard members.allSatisfy({ !$0.id.isEmpty }), Set(members.map(\.id)).count == members.count else {
            throw SharedVaultError.memberID
        }
        guard let signer = vault.latest.editors.first(where: { $0.id == signerID }),
              Data(base64Encoded: signer.key) == signerKey else { throw SharedVaultError.noSigner }
        if let newKey {
            guard vault.keyKind == .x25519, newKey.kind == .postQuantum else { throw SharedVaultError.signerChanged }
            // 切り替えでは、メンバーと役割を変えない。鍵のそろわない人を、確かめないまま外したり閲覧者にしたりしないため。
            guard roles == SharedRoster(vault).roles else { throw SharedVaultError.switchRoster }
        }
        guard let current = members.first(where: { $0.id == signerID }), current.isEditor,
              current.recipient == newKey?.recipient ?? vault.members.first(where: { $0.id == signerID })?.recipient else {
            throw SharedVaultError.signerChanged
        }

        // 同じ行から役割と編集者を決め、両方の一覧で編集者の ID を一致させる。
        var roster: [SharedMember] = [], editors: [SharedEditor] = []
        var recipients = Set<String>(), keys = Set<Data>()
        for member in members {
            try SharedMemberInvitation.validateContact(name: member.name, email: member.email)
            guard recipients.insert(member.recipient).inserted else { throw SharedVaultError.duplicateRecipient }
            try SharedKey.validateRecipient(member.recipient)
            if let key = member.signingKey {
                guard keys.insert(key).inserted else { throw SharedVaultError.duplicateSigningKey }
                try SharedMemberInvitation.validateSigningKey(key)
                editors.append(SharedEditor(id: member.id, key: key.base64EncodedString()))
            }
            roster.append(SharedMember(id: member.id, name: member.name, email: member.email,
                                       role: member.isEditor ? "editor" : "viewer", recipient: member.recipient))
        }
        guard Set(roster.map { SharedKey.kind(of: $0.recipient) }).count == 1 else { throw SharedVaultError.mixedKinds }
        // 1つのファイルの宛先は、復号するときに age が1,024人までに限る。
        guard roster.count <= 1024, SharedVault.recipientList(roster).count <= VaultCodec.argumentLimit else { throw SharedVaultError.tooManyMembers }
        return ValidatedRoster(members: roster, editors: editors, originalDigest: originalDigest, signerID: signerID)
    }
}

/// 検証に使った世代と署名者でだけ保存できる名簿。
struct ValidatedRoster: Sendable {
    let members: [SharedMember]
    let editors: [SharedEditor]
    fileprivate let originalDigest: String
    fileprivate let signerID: String

    func matches(_ vault: SharedVault, signer: String) -> Bool {
        originalDigest == vault.latest.digest && signerID == signer
    }
}
