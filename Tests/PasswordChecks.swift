import Foundation

extension RoundTrip {
    // パスワードの生成規則と、生成ボタンを出す欄の判定を確かめる。
    static func checkPasswordGenerator() {
        let ambiguous = Set("0O1Il")
        for (length, symbols) in [(20, true), (8, false), (64, true), (12, false)] {
            for _ in 0..<200 {
                let value = PasswordGenerator.generate(length: length, symbols: symbols)
                let chars = Array(value)
                require(chars.count == length, "生成した長さ")
                require(chars.contains(where: PasswordGenerator.uppercase.contains) && chars.contains(where: PasswordGenerator.lowercase.contains)
                        && chars.contains(where: PasswordGenerator.digits.contains), "英大文字・英小文字・数字を含む")
                require(chars.contains(where: PasswordGenerator.symbols.contains) == symbols, "記号の有無")
                require(chars.allSatisfy { $0.isASCII && !ambiguous.contains($0) }, "許可した文字だけを使う")
            }
        }
        require(PasswordGenerator.generate(length: 3, symbols: true).count == 8 && PasswordGenerator.generate(length: 99, symbols: true).count == 64, "長さの範囲")

        let details = #"""
        {"fields":[{"designation":"username","type":"P","value":"利用者"},{"designation":"password","value":""},
                   {"name":"password","value":"x"},{"type":"P","value":"y"},{"name":"pin","value":"z"},{"name":"username","type":"P","value":"u"}],
         "sections":[{"fields":[{"k":"concealed","n":"password","t":"秘密","v":"a"},{"k":"concealed","n":"pin","t":"暗証","v":"b"},
                                {"k":"string","n":"password","t":"文字","v":"c"}]}],
         "notesPlain":"ノート"}
        """#
        let fields = VaultField.read(details)
        require(fields.map(\.canGeneratePassword) == [false, true, true, true, false, false, true, false, false, false], "生成ボタンを出す欄")
    }
}
