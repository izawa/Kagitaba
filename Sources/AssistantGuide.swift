import Foundation

/// 「利用マニュアル…」で渡す、利用者の AI アシスタントへの頼み方の文面。
///
/// 配布したビルドは、そのバージョンのタグの入口（`ASSISTANTS.md`）を指し、AI がアプリに合う資料を読むようにする。
/// それ以外（Developer ID で署名していないビルド、入口がまだ無いバージョン、読めないバージョン）は `main` の入口を指す。
enum AssistantGuide {
    /// タグに `ASSISTANTS.md` がある最初のバージョン。
    static let firstTaggedVersion = AppUpdate.Version("0.8.2")!

    /// `main` か、タグ `v<バージョン>`。
    static func ref(version: String, released: Bool) -> String {
        guard released, let parsed = AppUpdate.Version(version), parsed >= firstTaggedVersion else { return "main" }
        return "v\(parsed)"
    }

    static func entryURL(version: String, released: Bool) -> URL {
        URL(string: "https://raw.githubusercontent.com/\(AppUpdate.repository)/\(ref(version: version, released: released))/ASSISTANTS.md")!
    }

    /// AI アシスタントに渡す文面。最後の行に、利用者がしたいことを書き足す。
    /// 自分でビルドしたものは、前のリリースの番号を持っている。番号だけを書くと、AI はそのタグを読み、その後に足した機能を見落とす。
    /// そこでコミットを添え、入口の 1 章の「自分でビルドしたもの」の読み方に従わせる。
    static func prompt(version: String, commit: String, released: Bool) -> String {
        let url = entryURL(version: version, released: released).absoluteString
        let using = released ? "Kagitaba \(version) " : "自分でビルドした Kagitaba（バージョン \(version)、コミット \(commit)）"
        return "\(using)を使っています。\n\(url) を読んで、その指示に従って答えてください。\n\nしたいこと："
    }
}
