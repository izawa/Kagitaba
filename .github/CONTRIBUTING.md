# 開発への参加

## 実データの扱い

開発と試験には架空のデータだけを使ってください。実物の保管庫、パスフレーズ、復号した JSON を、コミット、Issue、Pull Request、ログに含めないでください。`.gitignore` は `*.age`、`*.jsonl`、`*.agilekeychain/`、`*.1password` を除外していますが、ほかの名前で保存したファイルは除外されません。脆弱性の報告は [SECURITY.md](SECURITY.md) の手順に従ってください。

## ディレクトリ構成

| パス | 内容 |
|---|---|
| `Sources/` | アプリ本体（Swift） |
| `Bridge/` | age による暗号化と JSON 処理を担う、Swift から呼ぶ Go のブリッジ |
| `cmd/agiledump/` | 旧 1Password から移行するための取り込みコマンド（Go） |
| `internal/` | 取り込みコマンドが使う、旧保管庫の復号（`keychain`）と暗号化アーカイブの書き出し（`exporter`） |
| `testdata/` | Go の試験に使う架空の旧保管庫 |
| `tools/fixture/` | 手作業での動作確認に使う架空の保管庫を作るプログラム（`./build.sh fixture`） |
| `tools/*.sh` | アイコンの生成（`make-art.sh`）、dmg の作成（`make-dmg.sh`）、配布物の署名と公証（`release.sh`）。[docs/release.md](../docs/release.md) を参照 |
| `Bundle/` | アプリバンドルに同梱する `Info.plist`、アイコン、依存ライブラリのライセンス。`Art/` はアイコンと dmg の背景の原画（SVG）、`DMG/` は dmg に使う画像 |
| `Tests/` | アプリの実行形式の試験（Swift） |
| `docs/` | 開発者向けの資料。保管庫の形式は [docs/format.md](../docs/format.md)、取り込みコマンドは [docs/agiledump/](../docs/agiledump/README.md) にまとめている |
| `go.mod`・`go.sum` | ブリッジと取り込みコマンドが共有する Go モジュールの定義 |
| `build.sh` | ビルドと試験の入口 |
| `build/` | ビルド成果物とキャッシュ。Git の管理対象外 |

## ビルドと試験

README の「ビルドと検証」に記載した環境で、次のコマンドを実行します。変更を提出する前に、試験が成功することを確かめてください。

```sh
./build.sh test
```

画面を変更した場合は、[手作業での動作確認](../docs/manual-test.md)のうち関係する節を `build/Kagitaba.app` で確かめてください。画面の試験はありません。

## 変更の方針

- 保管庫ファイルの未編集の行は、バイト列を変えずに保存する。この性質を崩す変更には試験を追加する。
- 平文を一時ファイルに書き出さない。平文を保持するバッファは、使い終わったら消去する。
- Go の依存を変えた場合は、`Bundle/third-party-licenses.txt` を更新する。
- 利用者に見える動作や保存形式を変えた場合は、README と `docs/` を更新する。

## コミットメッセージ

1行目に変更内容を日本語で簡潔に書きます。必要なら1行空けて、理由や影響を書きます。
