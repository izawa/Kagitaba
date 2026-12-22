# 読み取り形式と移行用アーカイブ

## 項目と索引

`data/default/encryptionKeys.js` の JSON から鍵を読み、PBKDF2-HMAC-SHA1 と AES-128-CBC で鍵を復号する。マスターパスワードの確認には `SL5` が指す鍵を使う。同じ鍵で `validation` を復号し、復号した鍵とバイト単位で照合する。`1password.keys` と `.1password.keys` の優先順位と互換性は未確認のため、この2ファイルへの自動切り替えは行わない。[公開参照実装の鍵処理](https://github.com/Roguelazer/onepasswordpy/blob/6d96ab49fb0ecaf2b9bea3c23fe8a0defa2c91c4/onepassword/crypt_util.py)

各 `.1password` を物理ファイル単位で読む。項目の `keyID`、またはセキュリティレベルに対応する鍵を使う。レベルが省略された場合は `SL5` を使う。復号後にパディング、UTF-8、JSON オブジェクトの構文を検査する。旧形式の CBC 暗号文には認証タグがないため、これらの検査だけで元データの真正性を証明することはできない。[1PasswordAnywhere 公開配布版](https://com-agilebits-users.s3.amazonaws.com/brenty/1PasswordAnywhere.zip)・[暗号化項目の読み取り例](https://sosedoff.com/2015/05/30/exploring-1password-crypto.html)

`contents.js` は配列の JSON として読み、各行の先頭の UUID と物理ファイル内の UUID を照合する。索引の重複、索引だけにある UUID、物理ファイルだけにある UUID、項目の重複、ファイル名の不一致を記録する。索引と物理項目の削除フラグが矛盾する場合（`deletion_conflict`）と、物理項目の削除フラグを解釈できない場合（`item_deletion_unknown`）は、理由を `issues` に記録し、`deleted` を書かずに確定を保留する。削除フラグまたは墓標レコード（`system.Tombstone`）を識別しても元のレコードを残す。複数の保管庫では同じ UUID が出現し得るため、移行時には取得元も参照する。

## 添付と付随ファイル

`a/default/files/<親候補>/<添付候補>` 以下の通常ファイルを元のバイト列のまま保存する。両方の名前が32桁の16進数であれば識別子として記録し、親候補に対応する項目の有無と重複を調べる。これはディレクトリ構造から推定した関係である。

先頭が `Salted__` で親候補を一意に復号できた場合に限り、その項目と同じ鍵・旧形式の暗号方式で復号を試す。パディング検査を通ったバイト列を候補として併記する。実際の添付での鍵の選択や格納形式は未検証である。保存できた添付はすべて `attachment_needs_verification` とし、終了コードを 1 にする。元の保管庫を保持し、既知の元ファイルとの照合に使う。`.def` は通常ファイルならバイト列を保存し、添付本体と同じディレクトリにある同一識別子の `.def` と `.icn` は付随ファイルとして別に数え、元バイト列を保存する。対応する本体を確認できないファイルは、未知の添付候補に残す。その他のアイコンとサムネイルは件数を記録する。

## スキーマ 2

スキーマ 1 では添付ディレクトリ内の定義とアイコンも `attachment` として保存した。スキーマ 2 では本体との対応を確認できたものを `definition` または `icon` として保存する。

アーカイブには age のパスフレーズ方式を使う。復号すると、1行につき1個の JSON オブジェクトが得られる。[age の仕様](https://age-encryption.org/v1)

| `kind` | 内容 |
|---|---|
| `header` | スキーマ番号、取得元形式、指定した絶対パス、プロファイル、UTC の取得日時。バックアップ日時が不明な場合は `backup_at: null` |
| `keyset` | 元のマスターパスワードで暗号化された鍵一覧。後日、未解読の項目を再処理するときに使う |
| `index` | 索引の元バイト列と処理結果 |
| `item` | 元の相対パス、識別子、削除フラグ、元バイト列、復号できた JSON オブジェクト `details` |
| `attachment` | 相対パス、識別子と親の候補、元バイト列、取得できた場合は復号候補 |
| `definition` | `.def` の相対パスと元バイト列 |
| `icon` | 添付本体に対応するアイコンの相対パス、識別子と元バイト列 |
| `issue` | 読めなかった場所、欠落した項目などを追跡するための記録 |
| `summary` | 末尾の集計。コマンドが表示する集計と同じ内容 |

`source_base64` は元のバイト列を Base64 で表す。読み取れなかったファイルは状態と理由を記録する。`details` は数値を浮動小数点に変換せず、未知のキー、階層、配列を保持する。`path` は来歴情報であり、展開先のファイル名には使わない。

1ファイルの読み取り上限は鍵一覧が 1 MiB、項目・索引・単独の定義が 8 MiB、添付本体とその付随ファイルが 64 MiB。ディレクトリの深さは16段、列挙は10万エントリまでとする。鍵一覧は64件、鍵導出は1件200万回、合計800万回までとする。どれも上限と同じ値までは受け付ける。上限を超えた場合の終了状態は鍵・保管庫の検査失敗または対象ファイルの部分失敗となる。

## Kagitaba で個人用の保管庫を読み書きする

Kagitaba は、上記のアーカイブを日常的に使う保管庫として開き、編集して保存する。読み込みでは、先頭行が `header`（スキーマ 1 または 2）、末尾行が `summary` であり、その間に両者がないことを要求する。行は LF で区切り、長さが 0 の行は捨てる。CRLF の改行には対応しない。暗号文と復号した内容は、それぞれ 256 MiB までとする。

保存時、編集していない行は内容を元のバイト列のまま書き出し、各行の末尾に LF を付ける。`header` と `summary` も書き換えないので、スキーマ番号は開いたときの値のまま残り、`summary` は救出時点の集計のままとなる。編集した `item` 行は、変更したキーを置き換えて JSON として再出力する。このとき、その行のキーの順序や文字列のエスケープ表現が変わることがある。

編集できるのは、`status` が `recovered` で、`source_base64` 内の種別が `system.Tombstone` でない `item` 行に限る。Kagitaba は次のフィールドを書き込む。

| フィールド | 書き込む契機 | 内容 |
|---|---|---|
| `vault_title` | 項目か添付の変更を適用したときだけ書き込む | 編集後のタイトル。表示では `source_base64` 内の `title` より優先する |
| `vault_url` | 項目の編集でウェブサイトを変えたとき | 編集後のウェブサイト。表示では `source_base64` 内の `location` より優先する |
| `vault_url_confirmed` | 項目の編集でウェブサイトを変えたとき | `true`。利用者がウェブサイトを書いた印。Chrome 拡張機能の照合には、`vault_url` がある項目のうち、この印があるか、`vault_url` が `location` と違う（`location` がない場合を含む）もののウェブサイトだけを使う |
| `deleted` | ゴミ箱への移動と復元、削除の状態が未確定の項目での「項目として残す」 | 現在のゴミ箱状態。救出時の値を上書きする |
| `details` | 値の編集、欄の追加・改名・削除、詳細 JSON の編集 | 編集後の項目内容。JSON オブジェクトに限る |
| `vault_category` | Kagitaba で項目を追加したとき | 項目の種類。`webforms.WebForm`、`securenotes.SecureNote`、`wallet.financial.CreditCard`、`wallet.computer.License` は、旧 1Password の `typeName` と同じ文字列。無線 LAN の `wireless.Router` は、旧 1Password の実例で確かめていない、Kagitaba が決めた名前 |
| `vault_login_origins` | Chrome 拡張機能の承認の画面でログイン先を加えたとき、編集画面でログイン先を削除したとき | 項目に加えたログイン先。`https://` とホスト名（小文字、国際化ドメインは Punycode）と、既定でないときだけ `:` とポート番号をつないだ文字列の配列。空になったらキーを消す |
| `vault_created_at` | Kagitaba で項目を追加したとき | 作成日時。1970年1月1日 UTC からの秒数（整数） |
| `vault_updated_at` | 項目を追加したとき、項目の中身を実際に変えたとき | 更新日時。形は `vault_created_at` と同じ。タイトル、ウェブサイト、欄、ノート、詳細 JSON、ログイン先、添付を変えたとき、ゴミ箱へ移したとき・戻したときに書く。編集を適用しても、何も変えていなければ書かない |

`vault_title`、`vault_url`、`vault_url_confirmed`、`vault_category`、`vault_login_origins`、`vault_created_at`、`vault_updated_at` は Kagitaba 独自のフィールドである。作成日時と更新日時は一覧の並べ替えにだけ使う。参照日時は保管庫に書かない（この Mac の Kagitaba の設定に、保管庫のパスと項目の識別子のハッシュで記録する）。`vault_created_at`・`vault_updated_at` がない項目は、`source_base64` 内の `createdAt`・`updatedAt`（直下になければ `openContents` の中。1Password の Agile Keychain が書く Unix 秒）を使う。どちらもないか、1 から 253402300799 までの整数でなければ、日時なしとして扱う。0.6.1 までの Kagitaba は、このキーを読まないが残す（そのバージョンで編集しても更新日時は変わらない）。`vault_login_origins` が文字列の配列でない項目では、ログイン先を加えることも削除することもできない（壊れた値を黙って上書きしない）。項目や添付に変更があるときだけ、適用時に `vault_title` が書き込まれる。`vault_url` は、ウェブサイトを変えたときだけ書き込む（以前のバージョンでは、値を変えていなくても書き込んでいた）。`source_base64` は書き換えないので、救出時のタイトルとウェブサイトはそこに残る。種類の表示は `source_base64` 内の `typeName` を優先し、それがない項目（Kagitaba で追加した項目）だけ `vault_category` を使う。編集できるかどうかは `vault_category` に関係なく、`source_base64` 内の種別で決める。

### 追加した欄

Kagitaba の編集画面で足した欄は、`details.sections` の中の、`name` が `kagitaba_custom` の節（表示名は「追加した欄」）に入る。節がなければ末尾に作る。欄は次の形で、`n` は `kagitaba_` で始まる。名前の変更と削除は、この節の `kagitaba_` で始まる欄に限る。ほかの節の欄と、`details.fields`、`notesPlain` は、値の編集だけができる。

```json
{"name":"kagitaba_custom","title":"追加した欄","fields":[{"k":"string","n":"kagitaba_<識別子>","t":"<名前>","v":"<値>"}]}
```

`k` はテキストなら `string`、伏せ字なら `concealed` である。複数行のテキストの欄は、`k` を `string` にし、1Password と同じ属性 `"a":{"multiline":"yes"}` を足す。Kagitaba は、この属性のある欄、`notesPlain`、改行を含む値の欄（パスワードの欄を除く）を、複数行の欄として表示・編集する。属性は欄を足すときだけ書き、値の変更と改名では欄の残りのキーとともに保つ。0.6.1 までの Kagitaba は属性を読まないが、保存しても属性と値は残る。欄の追加・改名・削除でも、ほかの節の欄、未知のキーと値、数値の精度は保つ（空白や文字列のエスケープの書き方は変わることがある）。次の項目では、欄の追加・改名・削除を受け付けない。`sections` が配列でない（`null` を含む）項目、節に重複キーのある項目やオブジェクトでない節を持つ項目、追加した欄の節が2つ以上ある項目、追加した欄の節の `fields` が配列でないか、その要素にオブジェクトでないものや重複キーのあるものがある項目。ほかの節の `fields` の形は問わない。`vault_category` が文字列でない項目は、種類の指定がないものとして読む。

Kagitaba で項目を追加すると、編集画面で「変更を適用」した時点で、`summary` の直前に次の形の `item` 行を挿入する。救出元を持たないので、`path` と `source_base64` はない。`vault_url` と `vault_url_confirmed` は、ウェブサイトを入力したときだけ入る。キーの順序は決まっていない。

```json
{"kind":"item","status":"recovered","id":"<ハイフンを除いた大文字の UUID>","vault_title":"…","vault_url":"…","vault_url_confirmed":true,"vault_category":"<種類>","vault_created_at":1797897600,"vault_updated_at":1797897600,"details":{…}}
```

項目を追加するときは、選んだ種類の雛形が `details` の初期値として表示される。ログインは `fields` にユーザー名とパスワード、セキュアノートは `notesPlain` だけ、クレジットカード・ソフトウェアライセンス・無線 LAN は `sections` に種類ごとの欄を持つ。どの種類も `notesPlain` を持つ。保存時には、入力した値が `item` 行の `details` に記録される。

Kagitaba で作った空の保管庫は、次の2行だけを持つ。救出元も救出時の集計もないので、`header` と `summary` にほかのフィールドはない。

```jsonl
{"kind":"header","schema":2}
{"kind":"summary"}
```

### Kagitaba で足した添付を保存する

ファイルを足して「変更を適用」を押すと、`summary` の直前に 1 ファイルにつき 1 行が追加される。スキーマ 1 と 2 で同じ形式を使う。0.8.6 以前の Kagitaba でも項目を「保管庫から削除」したときに添付が一緒に取り除かれるように、`kind` には `attachment` を使う。

```json
{"kind":"attachment","parent_candidate":"ABC","id":"0123456789AB4DEF8123456789ABCDEF","vault_filename":"client.p12","vault_data_base64":"YWJj"}
```

`parent_candidate` には親の `item` の `id` が入る。空の場合と、大文字と小文字を区別せずに比べてほかの項目と重なる場合は追加できない。添付の `id` はハイフンを除いた大文字の UUID である。同名のファイルにも別々の識別子が付く。

`vault_filename` にはフォルダ名を除いたファイル名が、`vault_data_base64` には選択時のバイト列を Base64 で表した文字列が入る。空のファイルでは空文字列になる。`path`、`source_base64`、`candidate_base64` は書き込まれず、`definition` と `icon` の行も作られない。

`vault_filename` と `vault_data_base64` の片方しかない行や、どちらかと `candidate_base64` が混在する行があっても、保管庫を開ける。該当する添付は一覧に残るが、プレビューも書き出しもできない。1Password から移した添付のプレビューと書き出しには、元のファイルと照合していない `candidate_base64` を使う。移した添付だけを取り除く操作はない。

追加できるファイルは 1 件につき 4 MiB までとする。選択時と適用時に、追加と取り除きを反映した復号後の JSON Lines 全体が 255 MiB 以下かを確かめる。Base64 の文字列と各行末の LF も含める。上限を超えた場合、すでに入力した下書きは残る。添付だけを変えた場合も親の `vault_updated_at` が更新される。適用前に足した添付をすぐ取り除いた場合は変更に数えない。

ゴミ箱の項目を「保管庫から削除」すると、その `item` 行を取り除く。その項目に関連付けている `attachment` 行（親候補を持つ項目が1件だけで、`attachment_parent_unresolved` がないもの）と、その添付とディレクトリ・親候補・識別子の3つが同じ `definition` と `icon` の行も取り除く。ほかの行は変えない。

## 共有保管庫をスキーマ 3 で保存する

共有保管庫は、名簿の全員の公開鍵で暗号化された標準の age ファイルである。公開鍵は、全員が X25519（`age1…`）か、全員が量子耐性（ML-KEM-768 と X25519 の組み合わせ。`age1pq1…`）のどちらかである。パスフレーズ方式で開けるのは個人用のスキーマ 1 と 2 に限る。共有保管庫を復号すると、次の順に並んだ JSON Lines が得られる。最終行を含む全行が LF で終わり、空行と CR は認められない。

1. `header` には `schema` の値 3 と、保管庫を識別する `vault_id`（大文字の16進数32桁）が入る。
2. `revision` と `signature` が第1世代から順に1組ずつ並ぶ。保存のたびに1組が追加される。`revision` には世代番号、直前の世代のハッシュ（第1世代では `null`）、署名者の ID、次の世代に署名できる編集者の ID と公開鍵、本文のハッシュが入る。
3. `roster` には保存のたびに生成される32バイトの乱数（Base64）と、現在のメンバーの ID、名前、メールアドレス、役割（`editor` または `viewer`）、復号用の公開鍵が入る。
4. 現在の項目と添付は、Kagitaba で追加した `item` と `attachment` の形式で記録される。`path`、`source_base64`、`candidate_base64` を含む行は受け付けられない。
5. 末尾には `{"kind":"summary"}` が1行置かれる。

保存できるのは、これらの行の全体が 255 MiB までのときである。

本文は `roster` の先頭から `summary` 末尾の LF までで、その SHA-256 が同じ世代の `revision` の `body_sha256` に入る。各世代の P-256 ECDSA 署名は、決まった接頭辞と `header` 行、当該世代の `revision` 行を連結したバイト列に対するものである。検証には直前の世代の `editors` にある署名用の公開鍵が使われる。第1世代だけは自身の `editors` が使われる。過去の本文は残らない。

各フィールドの符号化と署名の対象は [共有保管庫の設計の「ファイル形式」](sharing.md#ファイル形式)に、個人用との違いは[保管庫の構造の図](vault-structure.html)に示す。
