import Foundation

/// Chrome 拡張機能の手作業の確認に使う、架空のログイン項目5件の保管庫を作る（docs/manual-test.md の16節）。
/// 丁と戊は 1Password から移行した形で、ウェブサイトが移行元のデータ（location）にしかない。照合には使わず、加える先として勧める。
@main struct MakeVault {
    static func main() throws {
        let args = CommandLine.arguments
        func login(_ id: String, _ title: String, _ url: String, _ user: String, _ pass: String) -> String {
            #"{"kind":"item","status":"recovered","id":"\#(id)","vault_title":"\#(title)","vault_url":"\#(url)","vault_category":"webforms.WebForm","details":{"fields":[{"designation":"username","name":"username","value":"\#(user)"},{"designation":"password","name":"password","type":"P","value":"\#(pass)"}],"notesPlain":"結合の確認用の架空の項目"}}"#
        }
        func migrated(_ id: String, _ title: String, _ location: String, _ user: String, _ pass: String) -> String {
            let source = Data(#"{"typeName":"webforms.WebForm","title":"\#(title)","location":"\#(location)"}"#.utf8).base64EncodedString()
            return #"{"kind":"item","status":"recovered","id":"\#(id)","source_base64":"\#(source)","details":{"fields":[{"designation":"username","name":"username","value":"\#(user)"},{"designation":"password","name":"password","type":"P","value":"\#(pass)"}],"notesPlain":"結合の確認用の架空の移行した項目"}}"#
        }
        let lines = [#"{"kind":"header","schema":2}"#,
                     login("A1", "結合試験 甲", "https://localhost:8443/", "alice-test", "架空のパスワード-甲"),
                     login("A2", "結合試験 乙", "https://localhost:8443/login", "bob-test", "架空のパスワード-乙"),
                     login("A3", "結合試験 丙", "https://127.0.0.1:8443", "carol-test", "架空のパスワード-丙"),
                     migrated("A4", "結合試験 丁", "https://127.0.0.1:8443/", "dave-test", "架空のパスワード-丁"),
                     migrated("A5", "結合試験 戊", "https://legacy.localhost:8443/", "erin-test", "架空のパスワード-戊"),
                     #"{"kind":"summary"}"#]
        let pass = "結合確認用の架空の合言葉"
        let plain = Data((lines.joined(separator: "\n") + "\n").utf8)
        _ = try VaultDocument(plain)
        try VaultFile.write(try VaultCodec.transform(2, plain, Data(pass.utf8)), to: URL(fileURLWithPath: args[1]), expected: nil)
    }
}
