# Chrome 拡張機能で入力できないサイトの記録

Chrome 拡張機能のボタンに「!」が出て入力できなかったサイトについて、フォームの形と入力できない理由を記録する。あとで、どのサイトがどの理由で入力できないかをまとめた資料を作ったり、入力の条件を広げるかを決めたりするときの材料にする。入力の条件そのものは、[Chrome 拡張機能の設計](browser-extension.md)の「第一段で作るもの」と「入力の流れ」にある。広げるときの考え方は、同じ文書の「後回しにするもの」にある。

## 入力できない理由

記録では、次の記号で理由を書く。記号は、拡張機能のフォームを調べるスクリプト（`BrowserExtension/form.js`）の判定に対応する。

| 記号 | 理由 | 「!」に出る説明 |
|---|---|---|
| 送信先 | フォームの送信先が同じ HTTPS オリジンでない（`action` が別のオリジン、`javascript:` の URL など） | 入力できるログインフォームがありません |
| GET | 送信の方法が POST でない。`method` を書いていないフォームは、`action` か、送信ボタンの `formmethod`・`formaction` を書いていれば、これに当たる。どれも書いていないフォームには入力する（設計の「スクリプトが送信するフォーム」） | 入力できるログインフォームがありません |
| 欄の目印 | パスワードの欄も `autocomplete="username"` の欄もない（ユーザー名だけを尋ねる GUI で、`autocomplete="username"` がない場合を含む） | 入力できるログインフォームがありません |
| 欄の組 | 「ユーザー名とパスワードが一つずつ」「ユーザー名だけ」「パスワードだけ」のどの形にも当たらない。ユーザー名の欄を一つに決められない場合も含む | 入力できるログインフォームがありません |
| 新規 | パスワードの欄が `autocomplete="new-password"` である | 入力できるログインフォームがありません |
| 見えない | 欄が見えない、編集できない、ほかの要素に隠れている | 入力できるログインフォームがありません |
| iframe | フォームが iframe の中にある | 入力できるログインフォームがありません |
| フォームなし | 欄がどの `<form>` にも関連付いていない | 入力できるログインフォームがありません |
| 複数 | 条件に合うフォームが二つ以上ある | ログインフォームが複数あります |

「入力できるログインフォームがありません」には複数の理由がまとまっているので、「!」の説明だけでは理由を一つに決められない。フォームの形を下の手順で確かめてから記録する。

## フォームの形の確かめ方

ログインページを Chrome で開き、デベロッパーツールのコンソールで次のスクリプトを実行する。ページの中身を読むだけで、値の入力や送信はしない。

```js
({
  url: location.href,
  frames: window.frames.length,
  forms: [...document.forms].map((f) => ({
    method: f.getAttribute("method"),
    action: f.getAttribute("action"),
    fields: [...document.querySelectorAll("input, button")].filter((e) => e.form === f).map((e) => ({
      tag: e.tagName, type: e.type, name: e.name,
      autocomplete: e.getAttribute("autocomplete"),
      formaction: e.getAttribute("formaction"), formmethod: e.getAttribute("formmethod"),
      role: e.getAttribute("role"), disabled: e.matches(":disabled"), readOnly: !!e.readOnly,
      hasSize: !!(e.offsetWidth || e.offsetHeight),
    })),
  })),
  outside: [...document.querySelectorAll("input")].filter((e) => !e.form).map((e) => ({ type: e.type, name: e.name })),
})
```

結果のうち、`method`、`action`、欄の `type` と `autocomplete`、iframe の数（`frames`）、フォームの外にある欄（`outside`）を記録に写す。`hasSize` は欄に大きさがあるかだけを示す。`true` でも、透明にされているか、画面の外にあるか、ほかの要素に隠れている欄には入力できないので、「見えない」かどうかはページを見て確かめる。実物のユーザー名やパスワードは記録に書かない。ユーザー名とパスワードを別の GUI で尋ねるページで、先の GUI を確かめるために値を入れる必要があるときは、確かめていないことを記録に残す。

## 記録

### さくらインターネットの会員認証

- URL：`https://secure.sakura.ad.jp/auth/login`
- 確かめた日：2026年12月13日
- 作り：Vue で作られた SPA で、送信はページのスクリプトが行う。
- フォーム：`<form>` に `method` も `action` もない。欄は、会員 ID（`type="text"`、`name="membercd"`）とパスワード（`type="password"`、`name="password"`）の二つで、どちらも `autocomplete="off"` である。
- 入力できない理由：GET（`method` がない）
- 補足：理由がこれだけなので、`method` を書いていないフォームを対象にすれば入力できる見込みがある。ただし、ページのスクリプトが動かずに Return で送信されると、会員 ID とパスワードが同じサイトの URL に載る。
- その後：0.8.4 で、`method` も `action` も書いていないフォームに対応した。ページのスクリプトが動かずにフォームがそのまま送信されようとすると、拡張機能が送信を止める。2026年12月15日に、本体 0.8.4 と、この対応を入れた拡張機能を使い、作者の Chrome で確かめた。承認すると会員 ID とパスワードが入り、「ログイン」を押すとログインできた。ボタンに「!」は付かなかった。

### mixi2 のログイン

- URL：`https://mixi.social/signin`
- 確かめた日：2026年12月15日
- 作り：React で作られた SPA で、メールアドレスだけを尋ねて「次へ」で進む一段目の GUI である。
- フォーム：`method` がなく、`action` は `javascript:throw new Error('React form unexpectedly submitted.')` である。欄は、メールアドレス（`type="email"`、`name="email"`、`autocomplete` の指定なし）の一つだけである。ほかに、送信ボタンと見えないリセットボタンがある。iframe はない。
- 入力できない理由：欄の目印（`autocomplete="username"` がない）、送信先（`javascript:` の URL）、GET（`method` がない）
- 補足：`action` の `javascript:` の URL は、スクリプトが動かずに送信されるとエラーで止まるので、値が URL に載らない。「次へ」の先でパスワードを尋ねる GUI と、その GUI のオリジンは確かめていない。
