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

  /** フォームと、フォームに関連付いた送信ボタンのどれもが、同じオリジンに POST で送るか。
   *  画像の送信ボタンは form.elements に含まれないので、文書全体から、関連付いたフォームで選ぶ。 */
  function submitsSafely(form, origin) {
    const action = formAction.call(form);
    const method = formMethod.call(form);
    if (!sendsHere(action, method, origin)) return false;
    for (const button of document.querySelectorAll("button, input")) {
      if (button.type !== "submit" && button.type !== "image") continue;
      if (ownerForm(button) !== form) continue;
      const target = button.hasAttribute("formaction") ? button.formAction : action;
      const how = button.hasAttribute("formmethod") ? button.formMethod : method;
      if (!sendsHere(target, how, origin)) return false;
    }
    return true;
  }

  /** フォームの中のユーザー名の欄。autocomplete="username" の欄がフォームに一つならそれ。
   *  指定がなければ、パスワードより前の候補が一つのときだけそれを使う。 */
  function usernameField(form, password) {
    // 指定のある欄が編集できなければ（読み取り専用でアカウント名を見せているなど）、別の欄には入れない。
    const tagged = [...formElements.call(form)].filter((element) =>
      typeof element.autocomplete === "string" && element.autocomplete.split(/\s+/).includes("username"));
    const usableTag = (element) => element instanceof HTMLInputElement && usernameTypes.has(element.type) && editable(element);
    if (tagged.length) return tagged.length === 1 && usableTag(tagged[0]) ? tagged[0] : null;
    const usable = fields(form).filter((element) => usernameTypes.has(element.type) && editable(element));
    const before = usable.filter((element) => element.compareDocumentPosition(password) & Node.DOCUMENT_POSITION_FOLLOWING);
    return before.length === 1 ? before[0] : null;
  }

  /** 条件に合うログインフォームを一つだけ探す。 */
  function examine(origin) {
    if (location.origin !== origin) return { reason: "ページのオリジンがタブの URL と一致しません" };
    if (document.visibilityState !== "visible") return { reason: "ページが表示されていません" };
    const forms = new Set([...document.querySelectorAll("input")]
      .filter((input) => input.type === "password" && ownerForm(input)).map(ownerForm));
    const found = [];
    for (const form of forms) {
      const passwords = fields(form).filter((element) => element.type === "password");
      if (passwords.length !== 1) continue;
      const password = passwords[0];
      if (!editable(password) || password.autocomplete.split(/\s+/).includes("new-password")) continue;
      const username = usernameField(form, password);
      if (!username || !submitsSafely(form, origin)) continue;
      found.push({ form, username, password, usernameType: username.type });
    }
    if (found.length === 1) return { found: found[0] };
    return { reason: found.length ? "ログインフォームが複数あります" : "入力できるログインフォームがありません" };
  }

  /** ページのスクリプトが値の設定を見落とさないよう、標準の設定を使ってからイベントを送る。 */
  function setValue(element, value) {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set.call(element, value);
    element.dispatchEvent(new Event("input", { bubbles: true }));
    element.dispatchEvent(new Event("change", { bubbles: true }));
  }

  /** 控えたときと同じフォーム、同じ要素、同じ種類のままか。 */
  function unchanged(origin, expected) {
    const now = examine(origin).found;
    return now && now.form === expected.form && now.username === expected.username &&
      now.password === expected.password && now.usernameType === expected.usernameType;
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
      return { ok: true };
    },

    fill(origin, token, username, password) {
      const expected = pending;
      pending = null;
      if (!expected || expected.token !== token) return { ok: false, reason: "入力の操作が一致しません" };
      if (!document.hasFocus()) return { ok: false, reason: "ページがフォーカスを持っていません" };
      // 承認を待つあいだに、フォームの差し替え、欄の種類の変更、2つ目のパスワードの欄の追加などがあれば入力しない。
      if (!unchanged(origin, expected)) return { ok: false, reason: "ログインフォームが変わりました" };
      setValue(expected.username, username);
      // ユーザー名の欄のイベントでページがフォームや値を変えていれば、パスワードは書かない。
      if (!document.hasFocus() || !unchanged(origin, expected)) return { ok: false, reason: "ログインフォームが変わりました" };
      if (expected.username.value !== username) return { ok: false, reason: "ページがユーザー名を受け付けませんでした" };
      setValue(expected.password, password);
      // パスワードの欄のイベントでページがフォームや値を変えていれば、入力できなかったものとして扱う。
      if (!unchanged(origin, expected) || expected.username.value !== username || expected.password.value !== password) {
        return { ok: false, reason: "ページが入力した値を受け付けませんでした" };
      }
      return { ok: true };
    },
  };
})();
