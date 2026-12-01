import Foundation

/// ブラウザの入力で照合する HTTPS のオリジン。ホスト名は小文字の ASCII（国際化ドメインは Punycode）、ポートは既定の 443 なら nil。
struct LoginOrigin: Equatable {
    let host: String
    let port: Int?

    /// `https://` とホスト名と、既定でないときだけ `:` とポート番号をつないだ、末尾にスラッシュのない文字列。
    var text: String { "https://" + host + (port.map { ":\($0)" } ?? "") }

    /// 項目のウェブサイトから作る。scheme のある HTTPS の URL に限り、パス、クエリ、フラグメントは無視する。
    /// ユーザー情報、末尾のドット、ホストの中の %、バックスラッシュ、制御文字を含むものは nil。
    init?(website: String) {
        guard !website.unicodeScalars.contains(where: { $0 == "\\" || $0.properties.generalCategory == .control }),
              let parts = URLComponents(string: website), parts.scheme?.lowercased() == "https",
              parts.user == nil, parts.password == nil, let encoded = parts.encodedHost else { return nil }
        let host = encoded.lowercased()
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        // 英数字とハイフンのラベルをドットでつないだものに限る。IP v6 のアドレスと、空のラベル（末尾のドットを含む）は対象外。
        guard !labels.isEmpty, labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }) else { return nil }
        // ポートを書いてあるなら、1〜65535 の数として読めなければならない（読めないと port が nil になり、省略と区別できない）。
        // 空のポート（`host:`）は、RFC 3986 のとおり省略と同じに扱う。
        if parts.rangeOfPort != nil, parts.port.map({ !(1...65535).contains($0) }) ?? true { return nil }
        self.host = host
        port = parts.port == 443 ? nil : parts.port
    }

    /// 拡張機能が送ったオリジン。正規の形（text と同じ文字列）でなければ nil。
    init?(request: String) {
        guard request.hasPrefix("https://"), let origin = LoginOrigin(website: request), origin.text == request else { return nil }
        self = origin
    }
}

/// ブラウザに渡せる項目。ユーザー名とパスワードの欄が一つずつに決まり、どちらの値も空でない。
struct LoginCandidate: Equatable {
    let row: Int
    let uuid: String
    let title: String
    let username: String
    /// 項目のウェブサイト。オリジンを加える先を選ぶ画面で見せる。
    var website = ""
}

extension VaultDocument {
    /// オリジンに一致し、ブラウザに渡せる項目。項目のウェブサイト（Kagitaba で書いたもの）か、項目に加えたログイン先のどれかと
    /// 完全に一致するものに限る。移行元のデータのウェブサイトは、改ざんされていないことを確かめられないので使わない。
    func loginCandidates(for origin: LoginOrigin) -> [LoginCandidate] {
        loginItems { entry in
            (entry.websiteVerified && LoginOrigin(website: entry.website) == origin) || entry.loginOrigins.contains { LoginOrigin(request: $0) == origin }
        }
    }

    /// 確かめていないウェブサイト（移行元のデータのもの）がオリジンに一致し、まだ候補ではなく、加える先にできる項目の行。
    /// 加える先として勧める。BrowserApproval は、一致する項目の有無にかかわらず毎回これを呼ぶ（応答時間に差を出さないため）。
    func unverifiedMatches(for origin: LoginOrigin) -> [LoginCandidate] {
        loginItems { entry in
            !entry.websiteVerified && LoginOrigin(website: entry.website) == origin && !entry.loginOriginsBroken &&
                entry.loginOrigins.count < Self.loginOriginLimit && !entry.loginOrigins.contains { LoginOrigin(request: $0) == origin }
        }
    }

    /// 加えられるログイン先の数の上限。
    static let loginOriginLimit = 64

    /// 一致しなかったオリジンを加える先として選べる項目。ログイン先を変えられない項目（壊れた vault_login_origins）と、上限に達した項目は除く。
    func loginItemsForAdding() -> [LoginCandidate] {
        loginItems { !$0.loginOriginsBroken && $0.loginOrigins.count < Self.loginOriginLimit }
    }

    /// ブラウザに渡せる項目のうち、条件に合うもの。棚が「項目」で、編集でき、種類がログインで、ユーザー名とパスワードが一つずつに決まる。
    private func loginItems(where matches: (Entry) -> Bool) -> [LoginCandidate] {
        entries.compactMap { entry in
            guard entry.shelf == .items, entry.editable, entry.category == "webforms.WebForm", matches(entry),
                  let login = loginCredentials(entry.id) else { return nil }
            return LoginCandidate(row: entry.id, uuid: entry.uuid, title: entry.title, username: login.username, website: entry.website)
        }
    }

    /// 項目の details.fields から、ユーザー名とパスワードを取り出す。欄は designation（空なら name）で選び、
    /// それぞれちょうど一つあり、値が空でない文字列のときだけ返す。
    func loginCredentials(_ row: Int) -> (username: String, password: String)? {
        guard let text = try? details(row),
              let root = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let fields = root["fields"] as? [Any] else { return nil }
        var found: [String: [Any]] = [:]
        for case let field as [String: Any] in fields {
            let designation = field["designation"] as? String ?? ""
            let key = designation.isEmpty ? field["name"] as? String ?? "" : designation
            if key == "username" || key == "password" { found[key, default: []].append(field["value"] as Any) }
        }
        guard let users = found["username"], let passwords = found["password"], users.count == 1, passwords.count == 1,
              let username = users[0] as? String, let password = passwords[0] as? String,
              !username.isEmpty, !password.isEmpty else { return nil }
        return (username, password)
    }
}
