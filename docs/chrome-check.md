# Chrome 拡張機能の実装前の確認

[Chrome 拡張機能の設計](browser-extension.md)で実装の前に確かめた、Chrome での手作業が要る二つの事項の手順である。結果は設計書の「通信方式の選択肢」と「承認の画面の出し方」に反映した。どちらも、使い捨ての部品で確かめる。部品は製品と重ならない識別子（`org.izawa.spike.chromecheck.*`）を持ち、確認用の Chrome のプロファイルだけで使う。

1. **Chrome からのホストの起動**：Chrome の中でネイティブホストを起動するのはどのプロセスか。親を Google Chrome に限る起動制約を付けたホストを、Chrome が起動できるか。別の `--user-data-dir` で起動した Chrome が、そのディレクトリの中のホストの登録ファイルを読むか。
2. **承認の画面の前面化**：Chrome が最前面のとき、本体が承認の画面を前に出して、キーボードで操作できるか。閉じたら Chrome のウインドウに戻れるか。

この手順では、利用者がデベロッパーモードで拡張機能を読み込む。利用者の操作なしに、細工したプロファイルへ拡張機能を読み込ませられるかは確かめない。

## 部品

`tools/chrome-check/build.sh` が、次の部品を `build/chrome-check/` に作る。Developer ID の証明書の名前を `SIGN_IDENTITY` に渡す。

```bash
SIGN_IDENTITY="Developer ID Application: …" tools/chrome-check/build.sh
```

| 部品 | 役割 |
|---|---|
| `host-plain` | 確認用のホスト（起動制約なし）。一件のメッセージを受け取り、自分と、自分を起動したプロセスとその親の、パスと署名の識別子、チーム ID を返す。承認役のアプリが動いていれば、承認の画面を出させ、閉じられてから結果とともに応答する |
| `host-constrained` | 同じホストに、親を Google Chrome（チーム `EQHXZ8M8AV`、識別子 `com.google.Chrome`）に限る起動制約を付けたもの |
| `ChromeCheckPrompt.app` | 承認役のアプリ。ホストからの知らせを受けて承認の画面を出す。起動の引数で、アプリを前に出す方式（`activate`）か、アプリを前に出さないパネル（`panel`）かを選ぶ |
| `extension/` | 確認用の拡張機能。ボタンを押すとホストを起動し、応答を受けてから、ボタンを押したウインドウが最前面に戻るまでの時間を測る。結果は、そのウインドウの選択しないタブに出る |
| `profile/` | 確認用の Chrome のプロファイル |

ホストは、応答するたびに結果を `~/Library/Logs/KagitabaChromeCheck.log` にも書く。起動制約で止められたホストは何も書かない。

`build.sh register` と `unregister` が消す登録ファイルは、この部品が書いたもの（`build/chrome-check/` のホストを指すもの）に限る。同じ名前の別の登録ファイルがあれば、消さずに止まる。

## 準備

1. 確認用のプロファイルで Chrome を起動する。普段の Chrome が動いていても、別のプロファイルの Chrome として起動する。

   ```bash
   open -na "Google Chrome" --args --user-data-dir="$PWD/build/chrome-check/profile" --no-first-run --no-default-browser-check
   ```

2. 新しく開いたウインドウで `chrome://version` を開き、「プロファイル パス」が `…/build/chrome-check/profile/Default` であることを確かめる。違えば普段の Chrome のウインドウなので、以下の操作をしない。以下の Chrome の操作は、すべてこのウインドウで行う。
3. `chrome://extensions` を開き、右上の「デベロッパー モード」を入れる。
4. 「パッケージ化されていない拡張機能を読み込む」で `build/chrome-check/extension` を選ぶ。
5. 表示された拡張機能の ID が、`build/chrome-check/extension-id` の内容と同じことを確かめる。
6. ツールバーの拡張機能のメニュー（パズルの形のボタン）で、「Kagitaba の確認用」を固定する。
7. システム全体の置き場所に、同じ名前の登録がないことを確かめる。次のコマンドが何も表示しなければよい。

   ```bash
   ls /Library/Google/Chrome/NativeMessagingHosts 2>/dev/null | grep chromecheck
   ```

以下の手順では、`https://example.com` を開いたタブで、固定したボタンを押す。押すたびに、同じウインドウに結果のタブが選択されない状態で開く。結果のタブの内容は、そのまま写して伝えてほしい。

## 確認1：Chrome からのホストの起動

### 1-1. 確認用のプロファイルの登録ファイルを読むか

登録ファイルの置き場所の効果を見るため、登録なし、確認用のプロファイルだけに登録、登録を消す、の三回を続けて試す。

1. 登録がない状態でボタンを押す。結果は「応答の前に切断された」で、`error` は `Specified native messaging host not found.` になるはずである。

   ```bash
   tools/chrome-check/build.sh unregister
   ```

2. 起動制約なしのホストを、確認用のプロファイルのディレクトリだけに登録して、ボタンを押す。

   ```bash
   tools/chrome-check/build.sh register profile plain
   ```

3. 登録を消して、ボタンをもう一度押す。

2 で「応答を受けた」になり、`reply.host.path` が `build/chrome-check/host-plain` を指し、1 と 3 で `not found` になれば、Chrome は `--user-data-dir` のディレクトリの登録ファイルを読んでいる。2 の結果の `reply.parent` と `reply.grandparent` に、ホストを起動したプロセスの識別子とチーム ID が出る。

2 も `not found` なら、確認用のプロファイルの登録ファイルは読まれていない可能性がある。このときは、通常の Chrome の置き場所に登録し直して、ボタンをもう一度押す。登録ファイルは普段の Chrome からも見えるが、拡張機能の ID が確認用のものなので、普段の拡張機能からは使われない。

```bash
tools/chrome-check/build.sh register default plain
```

こちらでも `not found` なら、置き場所のほかの原因（登録ファイルの解析の失敗や、ユーザー単位のホストを禁じる管理ポリシー）が考えられるので、確認1は判定できない。その結果をそのまま伝えてほしい。

### 1-2. 起動制約を付けたホストを Chrome が起動できるか

1-1 で応答を受けた置き場所に、起動制約付きのホストを登録してから、ボタンを押す。1-1 で `profile` で応答を受けたなら次のとおりにし、`default` なら `profile` を `default` に替える。

```bash
tools/chrome-check/build.sh register profile constrained
```

「応答を受けた」で、`reply.host.path` が `build/chrome-check/host-constrained` を指すなら、ホストを起動するプロセスが起動制約の親の要件（Google Chrome の識別子とチーム ID）を満たしている。

「応答の前に切断された」で `error` が `Native host has exited.` のときは、起動制約で止められたのか、ホストがほかの理由で終わったのかを、macOS の記録で見分ける。まず対照として、同じホストをシェルから起動し、止められたときの記録の形を見ておく。終了状態は137になるはずである。

```bash
build/chrome-check/host-constrained < /dev/null; echo $?
```

zsh では `log` が組み込みのコマンドになるので、`/usr/bin/log` と書く。対照では、`AMFI: Launch Constraint Violation (enforcing)` で始まり、`host-constrained` のパスと、親のプロセス（`failure proc`）の `/bin/zsh` を含む記録が出る。

```bash
/usr/bin/log show --last 2m --style compact --predicate 'eventMessage CONTAINS "Launch Constraint Violation"' | grep host-constrained
```

次に、ボタンを押した時刻を控え、2分以内に同じコマンドを実行する。控えた時刻に、対照と同じ形の記録があれば、起動制約で止められている。その記録の `failure proc` に、ホストを起動しようとした Chrome のプロセスのパスが出る。この場合は、1-1 の `reply.parent` の内容から、製品のホストに付ける親の要件を決める。違反の記録がなければ、ホストがほかの理由で終わった可能性があるので、記録とあわせて結果を伝えてほしい。

確認が終わったら、確認2のために、1-1 で応答を受けた置き場所に、起動制約なしのホストを登録し直す（`default` なら `profile` を置き換える）。

```bash
tools/chrome-check/build.sh register profile plain
```

## 確認2：承認の画面の前面化

承認の画面の出し方を2通り試す。どちらの方式でも、ボタンを押す前に Chrome のウインドウをクリックして、Chrome を最前面にしておく。確認用のホストが待つのをやめたとき（承認役のアプリから3秒以内に知らせが届かないか、2分以内に答えがないとき）は、承認役のアプリに画面を閉じさせる。承認役のアプリも、110秒たつと画面を自動で閉じる。

### 2-1. アプリを前に出す方式

1. 承認役のアプリを起動する。「待っています」と書いたウインドウが出る。

   ```bash
   open build/chrome-check/ChromeCheckPrompt.app --args activate
   ```

2. Chrome のウインドウをクリックしてから、ボタンを押す。
3. 承認の画面が出たら、マウスを使わずに、Return で「承認」を選んで閉じる。
4. 画面を閉じたあと、何もしないで、Chrome のウインドウが最前面に戻るか、`example.com` のタブが選ばれたままかを見る。
5. 同じ手順をもう一度行い、今度は Esc で「キャンセル」を選ぶ。さらにもう一度行い、Tab でボタンを移ってスペースで押す。Tab でボタンに移れるかは、macOS の「システム設定」→「キーボード」の「キーボードナビゲーション」の設定に左右されるので、その設定も伝えてほしい。

次の三つを、結果のタブの内容とあわせて伝えてほしい。

- 承認の画面が Chrome より前に出たか。出なかった場合、Dock のアイコンが跳ねるなど、何が起きたか
- Return、Esc、Tab とスペースのそれぞれで閉じられたか
- 閉じたあと、何もしなくても Chrome が最前面に戻ったか

結果のタブは次のように読む。`reply.prompt.error` があるときは、承認の画面が出なかったか、前の画面が残っていたので、その試行は前面化の判定に使わない。

| 値 | 意味 |
|---|---|
| `reply.prompt.mode`、`reply.prompt.choice` | 今回の方式と、選んだボタン（`approve` か `cancel`。自動で閉じたときは `timeout`） |
| `reply.prompt.appActive`、`reply.prompt.windowKey` | 画面を出して0.5秒後に、承認役のアプリが前面だったか、画面がキーボードの入力を受けていたか。0.5秒より前に閉じると `measured` が `false` になる |
| `reply.prompt.returnToPrevious` | 閉じたとき、前面だったアプリ（`frontmostBefore`）に前面を譲る要求をしたか。要求が受け付けられたことまでを示し、実際に戻ったかは示さない |
| `chromeFocusAfterClose` | `focused` は、ボタンを押したウインドウが10秒以内に最前面になったか。`waitedMs` は、拡張機能が応答を受けてから、最前面だと最初に確かめるまでのミリ秒数で、応答が届く前に戻っていれば0に近い値になる。10秒以内に確かめられなければ `10000` が入り、ウインドウが閉じられたときは `waitedMs` の代わりに `error` が入る |
| `originalTabStillSelected` | ボタンを押したタブが、同じウインドウで選ばれたままか |

### 2-2. アプリを前に出さないパネル

承認役のアプリを終了してから、パネルの方式で起動し直す。⌘Q は最前面のアプリに届くので、Chrome を誤って終了しないよう、終了には次のコマンドを使う。

```bash
osascript -e 'quit app "ChromeCheckPrompt"'
```

```bash
open build/chrome-check/ChromeCheckPrompt.app --args panel
```

そのあとは 2-1 の2〜5と同じ手順で試し、同じ三つを伝えてほしい。

## 後片付け

1. 承認役のアプリを終了する。

   ```bash
   osascript -e 'quit app "ChromeCheckPrompt"'
   ```

2. 確認用の Chrome を終了する。普段の Chrome も動いている場合は、確認用のウインドウを閉じる。
3. ホストの登録を消す。

   ```bash
   tools/chrome-check/build.sh unregister
   ```

4. 確認用のプロファイルと記録が不要なら消す。

   ```bash
   rm -rf build/chrome-check/profile ~/Library/Logs/KagitabaChromeCheck.log
   ```

## 結果の使い道

| 結果 | 設計への反映 |
|---|---|
| 1-1 で確認用のプロファイルの登録ファイルを読んだ | 細工したプロファイルの Chrome でも、拡張機能さえ読み込めればホストを起動させられる。利用者の操作なしに拡張機能を読み込めるかは未確認のまま残るが、設計は読み込めるものとして扱い、通信はソケットのままとする |
| 1-1 で確認用のプロファイルの登録ファイルは読まず、通常の置き場所の登録ファイルを読んだ | 通常の置き場所の登録ファイルは本体が書くので、細工したプロファイルの Chrome でも使われる。上の行と同じく、通信はソケットのままとする |
| 1-1 でどちらの置き場所でも応答がなかった | 確認1は判定できない。原因を調べてから、起動制約が境界になるか（通信を XPC に替えるか）を決める |
| 1-2 で起動制約付きのホストが止められた | 1-1 の `reply.parent` に合わせて、製品のホストの親の要件を直す |
| 2-1 で前に出せず、2-2 で前に出せた | 承認の画面をパネルにする |
| どちらでも Chrome に戻れない | 拡張機能が `take` を送る前の、ウインドウが最前面であることの確認を見直す |
