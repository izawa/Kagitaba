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

    func validated(against vault: SharedVault, signerID: String, signerKey: Data) throws -> ValidatedRoster {
        guard originalDigest == vault.latest.digest else { throw SharedVaultError.rosterChanged }
        guard !members.isEmpty, members.contains(where: \.isEditor) else { throw SharedVaultError.noEditors }
        guard members.allSatisfy({ !$0.id.isEmpty }), Set(members.map(\.id)).count == members.count else {
            throw SharedVaultError.memberID
        }
        guard let signer = vault.latest.editors.first(where: { $0.id == signerID }),
              Data(base64Encoded: signer.key) == signerKey else { throw SharedVaultError.noSigner }
        guard let current = members.first(where: { $0.id == signerID }), current.isEditor,
              current.recipient == vault.members.first(where: { $0.id == signerID })?.recipient else {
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
