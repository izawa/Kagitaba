import Foundation
import Security
import Darwin

/// Chrome 拡張機能との連携で、本体とネイティブホストが共有する識別。
enum BrowserExtension {
    /// 連携を許す拡張機能の ID。Chrome ウェブストアが決めたもので、手元から読み込む拡張機能も、
    /// manifest の key（ストアの公開鍵）で同じ ID になる。
    static let id = "iemkalfkngljmdfljdibijolbfoekhhl"
    /// 連携を許す拡張機能のオリジン。
    static let origin = "chrome-extension://\(id)/"
    /// ストアの拡張機能のページ（限定公開なので、検索や一覧には出ない）。
    static let storeURL = URL(string: "https://chromewebstore.google.com/detail/\(id)")!
    /// Native Messaging のホストの名前。
    static let hostName = "org.izawa.kagitaba"
}

/// Unix ドメインソケットの相手の署名の確認。本体はホストを、ホストは本体を確かめる。
/// XNU は、問い合わせた時点で相手のソケットを最後に使ったプロセスの ID からプロセスを引き直すので、
/// ID の再利用で取り違える余地がある。境界ではなく、手間を増やすための確認である（docs/browser-extension.md）。
enum PeerSignature {
    /// Developer ID で署名した Kagitaba の実行形式の要件。識別子だけを本体とホストで変える。
    static func requirement(_ identifier: String) -> String {
        """
        identifier "\(identifier)" and anchor apple generic and certificate leaf[subject.OU] = "FJYY683YHH" \
        and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists
        """
    }
    static let app = requirement("org.izawa.Kagitaba")
    static let host = requirement("org.izawa.Kagitaba.BrowserHost")

    /// ソケットの相手が要件を満たすか。
    static func matches(_ fd: Int32, _ requirementText: String) -> Bool {
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0 else { return false }
        let data = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        var requirement: SecRequirement?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: data] as CFDictionary, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}
