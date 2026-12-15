// ボタンを押したタブの最上位のフレームに、拡張機能の隔離された実行環境（isolated world）で入れる。
// フォームを調べる probe と、入力する fill を globalThis.kagitaba に置く。どちらも同じ条件でフォームを判定する。
// 控えた要素は、この実行環境の中にだけ置く。秘密は fill の引数で受け取り、結果として返さない。
(() => {
  if (globalThis.kagitaba) return;

  /** 操作ごとの控え。fill で一度使ったら消す。戻る・進むで文書を離れたときも消す。 */
  let pending = null;
  addEventListener("pagehide", () => { pending = null; });

  // フォームの部品の name や id は、フォームの組み込みのプロパティを隠せるので、標準の getter で読む。
  const formGetter = (name) => Object.getOwnPropertyDescriptor(HTMLFormElement.prototype, name).get;
  const formAction = formGetter("action");
  const formMethod = formGetter("method");
  const formElements = formGetter("elements");
  const ownerForm = (element) => Object.getOwnPropertyDescriptor(Object.getPrototypeOf(element), "form")?.get?.call(element) ?? null;
  /** 挙げた属性を一つも書いていないか。 */
  const omits = (element, ...names) => names.every((name) => !Element.prototype.hasAttribute.call(element, name));

  const usernameTypes = new Set(["text", "email", "tel"]);

  /** 表示されていて操作できるか。祖先の透明化や inert、fieldset による無効化も見る。 */
  function visible(element) {
    if (!element.isConnected || element.closest("[inert]")) return false;
    // モーダルのダイアログが開いていれば、その外の欄は操作できない。重なっていると最前面を見分けられないので、入力しない。
    const modals = document.querySelectorAll("dialog:modal");
    if (modals.length > 1 || (modals.length === 1 && !modals[0].contains(element))) return false;
    if (!element.checkVisibility({ opacityProperty: true, visibilityProperty: true, contentVisibilityAuto: true })) return false;
    const box = element.getBoundingClientRect();
    if (box.width <= 0 || box.height <= 0) return false;
    // 欄の中心が、ほかの要素（Shadow DOM の中のモーダルや、重ねた覆いなど）に隠れていないか。画面の外の欄も入力しない。
    const hit = document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2);
    return hit === element || element.contains(hit);
  }

  function editable(element) {
    return visible(element) && !element.matches(":disabled") && !element.readOnly;
  }

  const fields = (form) => [...formElements.call(form)].filter((element) => element instanceof HTMLInputElement);

  /** 送信先が同じ HTTPS オリジンで、方法が POST か。 */
  function sendsHere(action, method, origin) {
    let target;
    try {
      target = new URL(action, document.baseURI);
    } catch {
      return false;
    }
    return target.protocol === "https:" && target.origin === origin && method === "post";
  }

  /** フォームの送信のしかた。入力してよい形でなければ null。
   *  post：フォームと、フォームに関連付いた送信ボタンのどれもが、同じオリジンに POST で送る。
   *  script：method も action も書いていない。ページのスクリプトが送信するものとして扱い、入力の前から送信を見張る（guard）。
   *  画像の送信ボタンは form.elements に含まれないので、送信ボタンは文書全体から、関連付いたフォームで選ぶ。 */
  function submission(form, origin) {
    const action = formAction.call(form);
    const method = formMethod.call(form);
    const buttons = [...document.querySelectorAll("button, input")]
      .filter((button) => (button.type === "submit" || button.type === "image") && ownerForm(button) === form);
    const posts = sendsHere(action, method, origin) && buttons.every((button) => sendsHere(
      omits(button, "formaction") ? action : button.formAction, omits(button, "formmethod") ? method : button.formMethod, origin));
    if (posts) return "post";
    return omits(form, "method", "action") && buttons.every((button) => omits(button, "formmethod", "formaction")) ? "script" : null;
  }

  /** 送信を見張る欄（script のフォームに入力した欄）。秘密は持たない。 */
  const watched = new WeakSet();
  let guarding = false;

  /** script のフォームがそのまま GET で送信されると、name のある欄の値が、このページの URL に載る。その送信を止める。
   *  ページのリスナーが先に送信を止めていれば、何もしない。name のない欄と空の欄は、送信されても値が URL に載らないので、止めない。
   *  submit イベントが window まで届かない場合（ページが伝播を止めた、form.submit() を呼んだ）は止められない。 */
  function guard(inputs) {
    for (const input of inputs) watched.add(input);
    if (guarding) return;
    guarding = true;
    addEventListener("submit", (event) => {
      const form = event.target;
      if (event.defaultPrevented || !(form instanceof HTMLFormElement)) return;
      if (!fields(form).some((field) => watched.has(field) && field.name && field.value)) return;
      // ページが送信の直前に POST に変えていれば、値は URL に載らない。
      const button = event.submitter;
      const method = button && !omits(button, "formmethod") ? button.formMethod : formMethod.call(form);
      if (method !== "get") return;
      event.preventDefault();
      // 止めたことを、ツールバーのボタンに出す。拡張機能が入れ直されていれば、知らせずに済ませる。
      try {
        chrome.runtime.sendMessage({ kagitaba: "blocked" }).catch(() => {});
      } catch {}
    });
  }

  const hasToken = (element, token) => typeof element.autocomplete === "string" && element.autocomplete.split(/\s+/).includes(token);
  /** ユーザー名を入れられる欄か。 */
  const usableUsername = (element) => element instanceof HTMLInputElement && usernameTypes.has(element.type) && editable(element);
  /** 位置からユーザー名の欄と推定してよい欄か。用途を明示していない欄（autocomplete が空か、on・off・email・tel だけ）に限る。
   *  ワンタイムコード、名前、検索など、別の用途を明示した欄には入れない。 */
  /** 欄のまとまり（section-…）と、shipping などの修飾の指定は、用途の判定では無視する。 */
  const unspecific = new Set(["on", "off", "email", "tel"]);
  const modifiers = new Set(["shipping", "billing", "home", "work", "mobile", "fax", "pager", "webauthn"]);
  const guessableUsername = (element) => usableUsername(element) && element.getAttribute("role") !== "searchbox" &&
    element.autocomplete.toLowerCase().split(/\s+/).filter((token) => token && !token.startsWith("section-") && !modifiers.has(token))
      .every((token) => unspecific.has(token));
  /** autocomplete="username" の指定がある欄（input 以外も含む）。 */
  const taggedUsernames = (form) => [...formElements.call(form)].filter((element) => hasToken(element, "username"));

  /** フォームの中のユーザー名の欄。autocomplete="username" の欄がフォームに一つならそれ。
   *  指定がなければ、パスワードより前の候補が一つのときだけそれを使う。 */
  function usernameField(form, password) {
    // 指定のある欄が編集できなければ（読み取り専用でアカウント名を見せているなど）、別の欄には入れない。
    const tagged = taggedUsernames(form);
    if (tagged.length) return tagged.length === 1 && usableUsername(tagged[0]) ? tagged[0] : null;
    const before = fields(form).filter((element) => guessableUsername(element) &&
      (element.compareDocumentPosition(password) & Node.DOCUMENT_POSITION_FOLLOWING));
    return before.length === 1 ? before[0] : null;
  }

  /** フォームを一つ調べ、入力できる形なら、入力する欄（fields）と要素を返す。
   *  both：ユーザー名とパスワード。username：パスワードの欄がなく、autocomplete="username" の欄が一つだけ。
   *  password：既存のパスワードの欄（current-password の指定あり）が一つで、ユーザー名を入れられる欄がない。 */
  function loginForm(form, origin) {
    const passwords = fields(form).filter((element) => element.type === "password");
    let found = null;
    if (passwords.length === 1) {
      const password = passwords[0];
      if (!editable(password) || hasToken(password, "new-password")) return null;
      const username = usernameField(form, password);
      if (username) {
        found = { username, password, fields: "both" };
      } else if (hasToken(password, "current-password") && !fields(form).some(guessableUsername) && !taggedUsernames(form).some(usableUsername)) {
        found = { username: null, password, fields: "password" };
      }
    } else if (passwords.length === 0) {
      // 位置による推定はしない。検索窓や購読の欄と区別できないため。
      const tagged = taggedUsernames(form);
      if (tagged.length === 1 && usableUsername(tagged[0])) found = { username: tagged[0], password: null, fields: "username" };
    }
    if (!found) return null;
    const how = submission(form, origin);
    return how && { form, ...found, usernameType: found.username?.type ?? null, submission: how };
  }

  /** 条件に合うログインフォームを一つだけ探す。 */
  function examine(origin) {
    // タブの URL を読んでから文書が替わっていれば（blob:https: など）入力しない。
    if (location.protocol !== "https:" || location.origin !== origin) return { reason: "ページのオリジンがタブの URL と一致しません" };
    // URL のオリジンが同じでも、CSP の sandbox などで文書が別の（不透明な）オリジンで動いていれば入力しない。
    // window.origin は文書のオリジンを返す。この実行環境で読むので、ページのスクリプトには偽れない。
    if (window.origin !== origin) return { reason: "このページは、URL とは別のオリジンで動いています" };
    if (document.visibilityState !== "visible") return { reason: "ページが表示されていません" };
    const forms = new Set([...document.querySelectorAll("input")]
      .filter((input) => (input.type === "password" || hasToken(input, "username")) && ownerForm(input)).map(ownerForm));
    const found = [...forms].map((form) => loginForm(form, origin)).filter((login) => login);
    if (found.length === 1) return { found: found[0] };
    return { reason: found.length ? "ログインフォームが複数あります" : "入力できるログインフォームがありません" };
  }

  /** ページのスクリプトが値の設定を見落とさないよう、標準の設定を使ってからイベントを送る。 */
  function setValue(element, value) {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set.call(element, value);
    element.dispatchEvent(new Event("input", { bubbles: true }));
    element.dispatchEvent(new Event("change", { bubbles: true }));
  }

  /** 控えたときと同じフォーム、同じ要素、同じ種類、同じ入力する欄、同じ送信のしかたのままか。 */
  function unchanged(origin, expected) {
    const now = examine(origin).found;
    return now && now.form === expected.form && now.username === expected.username && now.password === expected.password &&
      now.usernameType === expected.usernameType && now.fields === expected.fields && now.submission === expected.submission;
  }

  globalThis.kagitaba = {
    /** この文書に、この操作の控えがあるか。take を送る前に確かめる。 */
    has(token) {
      return pending?.token === token;
    },

    probe(origin, token) {
      pending = null;
      const result = examine(origin);
      if (!result.found) return { ok: false, reason: result.reason };
      pending = { token, ...result.found };
      return { ok: true, fields: result.found.fields };
    },

    fill(origin, token, username, password) {
      const expected = pending;
      pending = null;
      if (!expected || expected.token !== token) return { ok: false, reason: "入力の操作が一致しません" };
      if (!document.hasFocus()) return { ok: false, reason: "ページがフォーカスを持っていません" };
      // 承認を待つあいだに、フォームの差し替え、欄の種類の変更、2つ目のパスワードの欄の追加などがあれば入力しない。
      if (!unchanged(origin, expected)) return { ok: false, reason: "ログインフォームが変わりました" };
      // 承認した欄の値だけが届く。控えた欄の値が届かなければ、何も書かない。
      if ((expected.username && typeof username !== "string") || (expected.password && typeof password !== "string")) {
        return { ok: false, reason: "Kagitaba から入力する値が届きませんでした" };
      }
      if (expected.submission === "script") guard([expected.username, expected.password].filter((field) => field));
      if (expected.username) {
        setValue(expected.username, username);
        // ユーザー名の欄のイベントでページがフォームや値を変えていれば、パスワードは書かない。
        if (!document.hasFocus() || !unchanged(origin, expected)) return { ok: false, reason: "ログインフォームが変わりました" };
        if (expected.username.value !== username) return { ok: false, reason: "ページがユーザー名を受け付けませんでした" };
      }
      if (expected.password) {
        setValue(expected.password, password);
        // パスワードの欄のイベントでページがフォームや値を変えていれば、入力できなかったものとして扱う。
        if (!unchanged(origin, expected) || (expected.username && expected.username.value !== username) ||
            expected.password.value !== password) {
          return { ok: false, reason: "ページが入力した値を受け付けませんでした" };
        }
      }
      return { ok: true };
    },
  };
})();
