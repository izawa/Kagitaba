# AgileDump

AgileDump は、手元の旧 1Password 保管庫から移行用の暗号化アーカイブを作るコマンドです。対象は指定した `.agilekeychain` の `default` プロファイルです。実行に 1Password 本体やネットワーク接続は要りません。作ったアーカイブは、Kagitaba の保管庫として開けます（容量の条件は次節の末尾を参照）。

## ビルド

macOS または Linux と Go 1.26 以降を使います。初回の依存ライブラリ取得にはネットワーク接続が必要です。次のコマンドはリポジトリの直下で実行します。この中の `go build` は、リポジトリの直下に `agiledump` を作ります。macOS では、`./build.sh` が Kagitaba と一緒に `build/agiledump` も作ります。配布用の dmg からインストールした場合は、`/Applications/Kagitaba.app/Contents/Helpers/agiledump` にあるので、ビルドは要りません。

```sh
go mod download
go test ./...
go build -o agiledump ./cmd/agiledump
```

## 保管庫の検査と保存

同期を止めた状態で保管庫を複製し、同期対象外のローカルディレクトリで以下を実行します。入力には複製のパスを指定します。例の `Personal.agilekeychain` を実際の名前に置き換えてください。ソースからビルドした場合は、`agiledump=` の値を、`go build` なら `/path/to/Kagitaba/agiledump`、`./build.sh` なら `/path/to/Kagitaba/build/agiledump` にします（`/path/to/Kagitaba` はこのリポジトリの場所）。

```sh
agiledump=/Applications/Kagitaba.app/Contents/Helpers/agiledump
"$agiledump" inspect ./Personal.agilekeychain
"$agiledump" verify ./Personal.agilekeychain
mkdir -m 700 ./recovery
"$agiledump" dump ./Personal.agilekeychain ./recovery/personal.jsonl.age
```

Kagitaba が開ける保管庫は、暗号化したファイルと復号した内容のどちらも 256 MiB までです。AgileDump はこの上限を確かめずに書き出すので、添付の多い保管庫では `dump` が成功しても Kagitaba で開けない場合があります。

`inspect` はパスワードを使わず、物理ファイル、添付候補、容量、索引との不一致を集計します。`verify` は端末でマスターパスワードを受け取り、鍵の照合と各項目の復号を試みます。`dump` でもマスターパスワードを入力し、続けて、アーカイブを開くための新しいパスフレーズを2回入力します。十分に長いパスフレーズを選び、アーカイブとは別に保管してください。

`dump` は暗号化を完了した後、アーカイブを読み戻して書き込み前のデータと照合します。照合に成功すると、指定した新規ファイル名で保存します。保存先には、元の保管庫の外にあり、他の利用者が書き込めない、自分が管理するディレクトリを使います。ハードリンクを使えないファイルシステム（exFAT など）には保存できません。

| 終了コード | 意味 |
|---|---|
| 0 | 対象範囲の処理が完了し、不一致を検出しなかった |
| 1 | 確認または再処理が必要な項目がある。`dump` は取得できた分を保存した |
| 2 | 入力、鍵の検証、端末入力、保存などに失敗した。表示された理由を確認する |

標準出力には集計を表示します。`items` は読み取り候補の物理ファイル数で、削除済みや破損も含みます。`verify` と `dump` では `items_recovered + items_failed` が `items` と一致します。`issues` の各件数は重複し得ます。たとえば同じ項目で UUID の重複とファイル名の不一致を検出します。`excluded` はサムネイル、アイコン、その他の付随ファイルの件数です。

`inspect` は復号しないため、`items_recovered` は 0 になります。`keys_invalid_or_missing` がある場合は、同じ集計の `key_diagnostic` で読み取り、JSON、主鍵参照、暗号文形式などのどの検査で失敗したかを確認できます。`attachment_sidecars` は、同じディレクトリに同じ識別子の本体が1件だけある、定義ファイルとアイコンの件数です。

## アーカイブの利用

ペイロードは UTF-8 の JSON Lines です。元の項目、復号した詳細、添付の元バイト列、処理結果を区別できます。添付の `candidate_base64` は復号候補です。項目との関連や内容を確認してから移行します。元のファイル名や MIME 型が項目に含まれていれば、元データに残ります。[レコード仕様と制限](../format.md)

`age` コマンドでアーカイブを開けます。次の例は末尾の集計だけを表示します。パイプ内には機密データを含む JSON が流れるため、信頼できるローカル端末で実行してください。

```sh
set -o pipefail
age --decrypt ./recovery/personal.jsonl.age | jq -c 'select(.kind == "summary") | .summary'
```

移行先でログイン項目、ノート、添付を確認するまで元の保管庫を保管してください。旧 SQLite、バックアップ ZIP、OPVault は対象外です。実保管庫での検証手順は[ローカル検証](security.md)に記載しています。

## ライセンス

AgileDump は Kagitaba の一部として MIT ライセンスで配布します。[ライセンス全文](../../LICENSE)・[依存ライブラリのライセンス](../../Bundle/third-party-licenses.txt)
