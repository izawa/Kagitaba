# 開発への参加

## 実データの扱い

開発と試験には架空のデータだけを使ってください。実物の保管庫、パスフレーズ、復号した JSON を、コミット、Issue、Pull Request、ログに含めないでください。`.gitignore` は `*.age`、`*.jsonl`、`*.agilekeychain/`、`*.1password` を除外していますが、ほかの名前で保存したファイルは除外されません。脆弱性の報告は [SECURITY.md](SECURITY.md) の手順に従ってください。

## ディレクトリ構成

| パス | 内容 |
|---|---|
| `Sources/` | アプリ本体（Swift）。Chrome 拡張機能との連携は `Browser*.swift`、`LoginOrigin.swift`、`ApprovalPanel.swift`、`Frames.swift` |
| `BrowserExtension/` | Chrome 拡張機能（JavaScript）。アプリの `Contents/Resources/` に同梱する |
| `ChromeHost/` | Chrome 拡張機能と本体を中継するネイティブホスト（Swift）。アプリの `Contents/Helpers/kagitaba-chrome-host` に同梱する |
| `Bridge/` | age による暗号化と JSON 処理を担う、Swift から呼ぶ Go のブリッジ |
| `cmd/agiledump/` | 旧 1Password から移行するための取り込みコマンド（Go） |
| `internal/` | 取り込みコマンドが使う、旧保管庫の復号（`keychain`）と暗号化アーカイブの書き出し（`exporter`） |
| `testdata/` | Go の試験に使う架空の旧保管庫 |
| `tools/fixture/` | 手作業での動作確認に使う架空の保管庫を作るプログラム（`./build.sh fixture`） |
| `tools/chrome-check/` | Chrome 拡張機能の実装前の確認に使った、使い捨ての部品。[docs/chrome-check.md](../docs/chrome-check.md) を参照 |
| `tools/browser-check/` | Chrome 拡張機能の手作業の確認に使う、試験用のページと保管庫を作るスクリプト。フォームを調べるスクリプトを Chrome で確かめる `form-check.mjs` もここにある |
| `tools/*.sh` | アイコンの生成（`make-art.sh`）、dmg の作成（`make-dmg.sh`）、配布物の署名と公証（`release.sh`）。[docs/release.md](../docs/release.md) を参照 |
| `Bundle/` | アプリバンドルに同梱する `Info.plist`、アイコン、依存ライブラリのライセンス。`Art/` はアイコンと dmg の背景の原画（SVG）、`DMG/` は dmg に使う画像 |
| `Tests/` | アプリの実行形式の試験（Swift） |
| `docs/` | 開発者向けの資料。保管庫の形式は [docs/format.md](../docs/format.md)、取り込みコマンドは [docs/agiledump/](../docs/agiledump/README.md)、Chrome 拡張機能は [docs/browser-extension.md](../docs/browser-extension.md) にまとめている |
| `go.mod`・`go.sum` | ブリッジと取り込みコマンドが共有する Go モジュールの定義 |
| `build.sh` | ビルドと試験の入口 |
| `build/` | ビルド成果物とキャッシュ。Git の管理対象外 |

## ビルドと試験

README の「ビルドと検証」に記載した環境で、次のコマンドを実行します。変更を提出する前に、試験が成功することを確かめてください。

```sh
./build.sh test
```

画面を変更した場合は、[手作業での動作確認](../docs/manual-test.md)のうち関係する節を `build/Kagitaba.app` で確かめてください。画面の試験はありません。

Chrome 拡張機能との連携は、本体とネイティブホストが互いの Developer ID の署名（Team ID `FJYY683YHH`）を確かめるので、アドホック署名のビルドや、ほかのチームの Developer ID で署名したビルドでは動きません。連携の承認と照合は `./build.sh test` で試験し、Chrome を通した確認は手作業での動作確認の16節で行います。16節の確認には配布元の証明書での署名が要るので、署名できない場合は、自動の試験の結果と、Chrome での確認をしていないことを Pull Request に書いてください。Chrome での確認は保守者が行います。

## 変更の方針

- 保管庫ファイルの未編集の行は、バイト列を変えずに保存する。この性質を崩す変更には試験を追加する。
- 平文を一時ファイルに書き出さない。平文を保持するバッファは、使い終わったら消去する。
- Go の依存を変えた場合は、`Bundle/third-party-licenses.txt` を更新する。
- 利用者に見える操作の名前、手順、使える条件、断る理由、保存形式、守る範囲を変えた場合は、同じ変更のなかで README と関係する `docs/`、`.github/SECURITY.md` を更新する。操作を足したり、消したり、名前や使える条件を変えたりした場合や、資料を動かした場合は、同じ変更のなかで `ASSISTANTS.md` の索引、言葉の説明、読むファイルも更新する。
- Chrome 拡張機能では、本体で承認した項目の、承認した欄の値だけをブラウザに渡す。候補の一覧や項目の有無を、応答の内容で拡張機能に知らせない（応答の時間に残る差は、設計書の「本体の状態と承認の失効」に既知の制約として書いてある）。拡張機能の権限（`activeTab`、`scripting`、`nativeMessaging`）を増やさない。
- 本体と拡張機能のあいだのメッセージの形を変えた場合は、版（`v`）を上げ、本体、ネイティブホスト、拡張機能をそろえて更新する。

## コミットメッセージ

1行目に変更内容を日本語で簡潔に書きます。必要なら1行空けて、理由や影響を書きます。
