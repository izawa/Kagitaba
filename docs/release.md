# 配布物の作り方

配布用の dmg と、Chrome ウェブストアに上げる拡張機能の zip と .crx は `tools/release.sh` で作る。アプリのビルド、Developer ID での署名、dmg の作成と署名、Apple の公証、公証の結果の添付（staple）、確かめまでを行う。GitHub Releases への公開はしない。

## 前もって要るもの

- 画面のある Mac。dmg のウインドウの見た目を Finder に設定させるので、初回は「Finder を操作しようとしています」の許可を求められる。
- ログインキーチェーンに置いた Developer ID Application の証明書と秘密鍵。既定は `Developer ID Application: Yukimitsu Izawa (FJYY683YHH)` で、同じ Team ID（`FJYY683YHH`）のほかの証明書は、環境変数 `SIGN_IDENTITY` で渡す。Chrome 連携と自動の入れ替えは、この Team ID の署名だけを受け付けるので、別のチームの証明書で署名したものは配らない。
  - この証明書の有効期限は 2027-12-10 である。期限を過ぎると新しい署名ができなくなるので、その前に Apple Developer のサイトで Developer ID Application の証明書を発行し直す。期限の前に署名した配布物は、時刻印を付けているので、期限のあとも開ける。
  - 秘密鍵の控えは、キーチェーンアクセスの「自分の証明書」から p12 に書き出して作る。書き出した p12 は、`openssl pkcs12 -in <p12> -info -nokeys -noout -legacy` の出力に `Shrouded Keybag` の行があれば、秘密鍵を含んでいる。
- `xcrun notarytool store-credentials` で保存した公証の認証情報。既定のプロファイル名は `developer-id-notary` で、ほかのものは環境変数 `NOTARY_PROFILE` で渡す。
  - 認証の方式は App 用パスワードである。プロファイルには Apple ID、チーム ID、App 用パスワードの 3 つが入り、ログインキーチェーンの `com.apple.gke.notary.tool` に保存される。App Store Connect の API キー（.p8）は使っていない。
  - この認証情報の控えは要らない。作り直すには、account.apple.com の「サインインとセキュリティ」で App 用パスワードを新しく作り、`xcrun notarytool store-credentials developer-id-notary --apple-id <Apple ID> --team-id FJYY683YHH` を実行する。パスワードは、コマンドが尋ねたときに入力する。引数で渡すと、シェルの履歴に残る。古いパスワードは同じページで失効する。
- .crx の署名用の秘密鍵（RSA 2048）。既定は `~/.config/kagitaba/crx-signing-key.pem` で、ほかのものは環境変数 `CRX_SIGNING_KEY` で渡す。この鍵はリポジトリにも Google アカウントにも置かない。なくすと、ストアのサポートに鍵の置き換えを頼むことになり、最大1週間かかる。
- Google Chrome。.crx の署名に使う。既定は `/Applications/Google Chrome.app` で、ほかのものは実行ファイルのパスを環境変数 `CHROME` で渡す。
- コミットした状態の作業ツリー。手元の変更（未追跡のファイルを含む）があると中止する。配布物とコミットを対応させるためである。
- 浅いクローンでない、完全な履歴。ビルド番号にコミット数を使うので、浅いクローンでは中止する。

## 手順

1. `Bundle/Info.plist` の `CFBundleShortVersionString`（版）と、`BrowserExtension/manifest.json` の `version` を同じ版に上げてコミットする。同じコミットで、そのバージョンで [ASSISTANTS.md 仕様の自己確認](assistants-self-check.md)をやり直して記録を書き換え、README の「AI アシスタントに尋ねる」にある準拠の宣言（まだなければ置く）と、例のバージョンを直す。資料はすべて手で書いているので、古さは機械では確かめない。機能を変える変更のなかで資料を直す決まりは、[.github/CONTRIBUTING.md](../.github/CONTRIBUTING.md) の「変更の方針」にある。ビルド番号（`CFBundleVersion`）は `build.sh` がコミット数を入れ、ビルドしたコミットを `KagitabaCommit` に入れる。どちらも「Kagitaba について」に「版 (ビルド番号, コミット)」の形で出る。コミットしていない変更があると、コミットの後ろに「+」が付く。
2. 次のコマンドで、署名した dmg を作り、公証を通す。公証では dmg を Apple に送る。

   ```sh
   tools/release.sh
   ```

   公証に提出せずに署名した dmg までを作るときは、`--no-notarize` を付ける。このときも、署名の時刻印のために Apple の時刻印サーバーには接続する。できる dmg の名前の末尾には `-unnotarized` が付く。

3. `build/Kagitaba-<版>-<CPU>.dmg` ができる。最後に表示される SHA-256 を控えておく。確かめ終えるまでは一時的な名前で作るので、途中で失敗しても前に作った dmg は残る。
4. `build/Kagitaba-extension-<版>.zip` もできる。アプリに同梱した拡張機能のうち、`tools/release.sh` の `files` に書いたファイルを入れ、manifest の `key` を除いたもので（拡張機能のファイルを増やしたら、`files` にも足す）、`key` から求めた ID が本体の許す ID と同じことと、拡張機能の版がアプリの版と同じことを確かめてから作る。Chrome ウェブストアの開発者ダッシュボードで、既存の Kagitaba のアイテムの「パッケージ」から、この zip を新しいパッケージとして上げ、審査に出す。新しいアイテムとして上げると ID が変わるので、そうしない。拡張機能はストアで自動で更新されるので、メッセージの形を変える版では、本体を先に配るなどの順番を決める（[設計書](browser-extension.md)の「メッセージ」）。

   同じ中身に署名した `build/Kagitaba-extension-<バージョン>.crx` もできる。`tools/make-crx.sh` が Chrome の `--pack-extension` で署名し、できた .crx について、公開鍵と ID が署名用の鍵のものであること、署名を検証できること、中身が zip に入れたファイルと同じことを確かめる。ストアのダッシュボードの「パッケージ」で「検証済み CRX アップロード」を有効にしたあとは、ストアは署名した .crx だけを受け付けるので、zip の代わりにこの .crx を上げる。有効にするときに貼る公開鍵は、`openssl pkey -in ~/.config/kagitaba/crx-signing-key.pem -pubout` で出す。

5. ビルドしたコミット（「Kagitaba について」に出るもの）に注釈付きのタグを付け、push する。

   ```sh
   git tag -a v<バージョン> <コミット> -m "Kagitaba <バージョン>"
   git push origin v<バージョン>
   ```

6. GitHub Releases に dmg を載せる。説明には、変わったことと、手順3で控えた SHA-256 を書く。拡張機能の zip と .crx は Chrome ウェブストアに上げるもので、Releases には載せない。

   ```sh
   gh release create v<バージョン> build/Kagitaba-<バージョン>-arm64.dmg --title "Kagitaba <バージョン>" --notes-file <説明のファイル>
   ```

   載せたあと、Releases のページから dmg を落とし、SHA-256 が控えたものと同じことを確かめる。

7. タグから、利用者の AI アシスタント向けの資料が取れることを確かめる。`https://raw.githubusercontent.com/izawa/Kagitaba/v<バージョン>/ASSISTANTS.md` と、そこから読ませる資料が取れることを確かめ、[ASSISTANTS.md 仕様の自己確認](assistants-self-check.md)の「公開したあとに足す確認」に、確かめた日と結果を書く。AI に答えさせて評価したときは、その結果も書く。この書き換えは、次のコミットとして `main` に入れ、公開したタグは書き換えない。必須の要件を満たしていないと分かったら、`main` の README の宣言を外し、記録に結果を書き、直したバージョンを公開する。

   アプリの「アップデートを確認…」は、最新のリリース（下書きと pre-release を除く）のタグ `v<バージョン>` と、その中の `Kagitaba-<バージョン>-<CPU>.dmg` と、GitHub が付ける SHA-256 の digest を読む。タグと dmg の名前はこの形のまま変えない。

アプリはビルドした Mac の CPU（`uname -m`、たとえば `arm64`）向けで、その CPU の Mac でだけ動く。dmg の名前の `<CPU>` はこれを示す。配布するのは Apple シリコンの Mac で作った `arm64` の dmg だけとし、Universal にはしない（2026-12-01 に決めた）。

配る前に、アプリ、取り込みコマンド、Chrome のネイティブホストの実行ファイルに、作業場所の絶対パス（ホームディレクトリ）が残っていないことを確かめ、残っていれば中止する。`build.sh` は、リンカーがデバッグ用の対応表（作業場所のパスを含む）を書かないよう `-Xlinker -S` を付け、Go の部分は `-trimpath` でビルドする。

dmg には、アプリと Applications への別名を置く。アプリの中には、取り込みコマンド `agiledump` と Chrome のネイティブホスト `kagitaba-chrome-host` を `Contents/Helpers/` に同梱している。3つの実行形式のどれにも Hardened Runtime と時刻印を付けて署名する。

## アイコンと dmg の画像

アイコンと dmg の背景の原画は `Bundle/Art/` の SVG である。原画を直したら `tools/make-art.sh`（librsvg の `rsvg-convert` が要る）を実行し、できた画像もコミットする。ビルドとリリースは、できた画像を使うだけである。

| 原画 | できる画像 | 使う場所 |
|---|---|---|
| `app-icon.svg` | `Bundle/AppIcon.icns` | アプリのアイコン（Dock、Finder） |
| `document-icon.svg` | `Bundle/DocumentIcon.icns` | Finder で `.age` ファイルに付ける書類のアイコン |
| `volume-icon.svg` | `Bundle/DMG/VolumeIcon.icns` | dmg をマウントしたときのディスクのアイコン |
| `app-icon.svg` | `BrowserExtension/icons/` の 16・32・48・128 の PNG | Chrome 拡張機能のアイコン。128 はストアの掲載のアイコンにも使う |
| `dmg-background.svg` | `Bundle/DMG/background.tiff` | dmg を開いたウインドウの背景（1 倍と 2 倍をまとめたもの） |

書類とディスクのアイコンは、アプリのアイコンを重ねて描く。`.age` は他のアプリも使う拡張子なので、書類のアイコンが Finder に出るかどうかは、その Mac で `.age` を開く既定のアプリによって変わる。
