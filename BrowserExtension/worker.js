// Kagitaba の拡張機能。ツールバーのボタン（またはショートカット）を押したタブのログインフォームに、
// Kagitaba 本体で承認した項目のユーザー名とパスワードを一度だけ入力する。手順は docs/browser-extension.md の「入力の流れ」。
// 秘密は保存せず、記録もしない。フォームは送信しない。

const host = "org.izawa.kagitaba";
const takeLimitMs = 10000;
// 本体が承認を待つのは2分まで（本体を起動して保管庫を開く時間を含む）。中継役が本体を起動するのに最大15秒かかるので、その分を足して待つ。
// 応答がなければ、ポートを閉じて操作を取り消す。
const approvalLimitMs = 150000;

const messages = {
  app_unavailable: "Kagitaba が起動していないか、連携を入れていません。Kagitaba を起動して保管庫を開き、「Kagitaba」メニューの「Chrome 拡張機能と連携する」にチェックを入れてください",
  locked: "Kagitaba の保管庫が開いていないか、ロックされています",
  busy: "Kagitaba がほかの処理の途中です",
  cancelled: "取り消しました",
  stale: "承認が失効しました",
  bad_request: "Kagitaba が要求を受け付けませんでした",
};

const stoppedMessage = "ページがログインを処理しなかったので、送信を止めました";

let running = false;
/** 今の操作のあいだに、form.js が送信を止めたタブ。入力が成功しても、止めた説明を消さない。 */
const stoppedTabs = new Set();

chrome.action.onClicked.addListener((tab) => {
  if (running) return;
  running = true;
  stoppedTabs.clear();
  fillOnce(tab)
    .then((problem) => show(tab.id, problem ?? (stoppedTabs.has(tab.id) ? stoppedMessage : null)))
    .catch((error) => show(tab.id, error?.message ?? String(error)))
    .finally(() => { running = false; });
});

/** 結果をボタンの表示に出す。問題がなければ表示を消す。 */
function show(tabId, problem) {
  chrome.action.setBadgeText({ tabId, text: problem ? "!" : "" });
  chrome.action.setTitle({ tabId, title: problem ? `Kagitaba：${problem}` : "Kagitaba から入力" });
}

// method を書いていないフォームに入力したあと、ページのスクリプトが送信を処理しなかったので、form.js が送信を止めた。
chrome.runtime.onMessage.addListener((message, sender) => {
  if (message?.kagitaba !== "blocked" || !sender.tab) return;
  stoppedTabs.add(sender.tab.id);
  show(sender.tab.id, stoppedMessage);
});

/** 操作ごとの乱数（英数字と - と _ の32文字）。 */
function token() {
  const bytes = crypto.getRandomValues(new Uint8Array(24));
  return btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

/** ポートの応答を一件ずつ待つ。待っていないときに届いた応答は、順序に合わないものとして控える。 */
function conversation(port) {
  let waiter = null;
  let early = null;
  let ended = null;
  const fail = (reason) => {
    ended = ended ?? reason;
    if (waiter) { const current = waiter; waiter = null; current.reject(new Error(ended)); }
  };
  port.onMessage.addListener((message) => {
    if (waiter) { const current = waiter; waiter = null; current.resolve(message); } else { early = early ?? message; }
  });
  port.onDisconnect.addListener(() => fail(chrome.runtime.lastError?.message ? "Kagitaba と連携できません" : "Kagitaba との接続が切れました"));
  return {
    get early() { return early; },
    abort: fail,
    /** 次の応答を limitMs まで待つ。 */
    next(limitMs) {
      if (early) return Promise.reject(new Error("Kagitaba から順序に合わない応答が届きました"));
      if (ended) return Promise.reject(new Error(ended));
      return new Promise((resolve, reject) => {
        const timer = setTimeout(() => fail("Kagitaba から応答がありません"), limitMs);
        waiter = {
          resolve: (message) => { clearTimeout(timer); resolve(message); },
          reject: (error) => { clearTimeout(timer); reject(error); },
        };
      });
    },
  };
}

/** 応答が版 2 で、キーの顔ぶれが期待どおりか。 */
function shaped(message, keys) {
  const actual = Object.keys(message ?? {}).sort();
  return message?.v === 2 && actual.length === keys.length && [...keys].sort().every((key, i) => key === actual[i]);
}

/** タブで一つのスクリプトを実行し、その結果を返す。 */
async function inject(target, func, args = []) {
  const [result] = await chrome.scripting.executeScript({ target, func, args });
  return result;
}

/** 控えたウインドウが最前面で、控えたタブが選ばれていて、控えた文書がそのタブにあり表示されるまで待つ。 */
async function waitForForeground(tabId, windowId, documentId, r) {
  const deadline = Date.now() + takeLimitMs;
  while (Date.now() < deadline) {
    const [window, tab] = await Promise.all([chrome.windows.get(windowId), chrome.tabs.get(tabId)]);
    if (!tab.active || tab.windowId !== windowId) throw new Error("タブが切り替わりました");
    if (window.focused) {
      // 別の文書に替わっていれば、Chrome が注入を拒む。
      // 戻る・進むで文書を離れていれば、文書の控えが消えている。
      const check = await inject({ tabId, documentIds: [documentId] },
        (t) => (globalThis.kagitaba?.has(t) ? document.visibilityState === "visible" && document.hasFocus() : null), [r]).catch(() => null);
      if (!check || check.result === null) throw new Error("ページが替わりました");
      if (check.result) return;
    }
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  throw new Error("Chrome のウインドウが前面に戻りませんでした");
}

/** 一回の入力。問題があればその説明を返す。 */
async function fillOnce(tab) {
  let url;
  try {
    url = new URL(tab.url ?? "");
  } catch {
    return "このページには入力できません";
  }
  // blob:https://… などは、URL から取り出したオリジンが HTTPS でも対象外にする。
  if (url.protocol !== "https:") return "HTTPS のページではありません";
  const origin = url.origin;
  const r = token();
  const target = { tabId: tab.id, frameIds: [0] };
  // 最初の await より前から、同じウインドウで別のタブに切り替えたことを見張る。切り替えたら、その操作を取り消す。
  let switched = false;
  let talk = null;
  let port = null;
  const onActivated = (info) => {
    if (info.windowId !== tab.windowId || info.tabId === tab.id) return;
    switched = true;
    talk?.abort("タブが切り替わりました");
    port?.disconnect();
  };
  chrome.tabs.onActivated.addListener(onActivated);
  try {
    await chrome.scripting.executeScript({ target, files: ["form.js"] });
    const probe = await inject(target, (o, t) => globalThis.kagitaba.probe(o, t), [origin, r]);
    if (switched) return "タブが切り替わりました";
    if (!probe?.result?.ok) return probe?.result?.reason ?? "ページを調べられませんでした";
    const documentId = probe.documentId;

    port = chrome.runtime.connectNative(host);
    talk = conversation(port);
    // 入力する欄は、フォームの形から決める（ユーザー名とパスワードを別の画面で尋ねるフォームでは片方だけ）。
    const fields = probe.result.fields;
    port.postMessage({ v: 2, op: "prepare", r, origin, fields });
    const first = await talk.next(approvalLimitMs);
    if (first.status !== "approved" || first.r !== r || !shaped(first, ["v", "status", "r"])) {
      return messages[first.status] ?? "Kagitaba の応答を解釈できません";
    }
    await waitForForeground(tab.id, tab.windowId, documentId, r);
    if (talk.early) return "Kagitaba から順序に合わない応答が届きました";
    port.postMessage({ v: 2, op: "take", r });
    const second = await talk.next(takeLimitMs);
    const needsUsername = fields !== "password";
    const needsPassword = fields !== "username";
    const fillKeys = ["v", "status", "r", ...(needsUsername ? ["username"] : []), ...(needsPassword ? ["password"] : [])];
    if (second.status !== "fill" || second.r !== r || !shaped(second, fillKeys) ||
        (needsUsername && typeof second.username !== "string") || (needsPassword && typeof second.password !== "string")) {
      return messages[second.status] ?? "Kagitaba の応答を解釈できません";
    }
    const filled = await inject({ tabId: tab.id, documentIds: [documentId] },
      (o, t, u, p) => globalThis.kagitaba?.fill(o, t, u, p) ?? { ok: false, reason: "ページが替わりました" },
      [origin, r, second.username ?? null, second.password ?? null]);
    return filled?.result?.ok ? null : filled?.result?.reason ?? "入力できませんでした";
  } finally {
    chrome.tabs.onActivated.removeListener(onActivated);
    port?.disconnect();
  }
}
