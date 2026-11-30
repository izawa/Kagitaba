// Chrome での確認に使う、使い捨ての拡張機能。ボタンを押すと確認用のホストを起動し、
// 応答を受けてから、ボタンを押したウインドウが最前面に戻るまでの時間を測って結果のタブに出す。
chrome.action.onClicked.addListener((tab) => {
  const started = Date.now();
  let answered = false;
  const port = chrome.runtime.connectNative("org.izawa.spike.chromecheck");
  port.onMessage.addListener(async (reply) => {
    answered = true;
    port.disconnect();
    // ホストは承認の画面が閉じてから応答する。ここからの時間は、応答を受けてから最初に最前面と確かめるまでの時間である。
    const focus = await waitForFocus(tab.windowId, 10000);
    const original = await chrome.tabs.get(tab.id).catch(() => null);
    show(tab.windowId, { result: "応答を受けた", elapsedMs: Date.now() - started, chromeFocusAfterClose: focus,
                         originalTabStillSelected: original?.active === true && original?.windowId === tab.windowId, reply });
  });
  port.onDisconnect.addListener(() => {
    if (!answered) {
      show(tab.windowId, { result: "応答の前に切断された", elapsedMs: Date.now() - started, error: chrome.runtime.lastError?.message ?? "" });
    }
  });
  port.postMessage({ op: "check" });
});

async function waitForFocus(windowId, limit) {
  const start = Date.now();
  while (Date.now() - start < limit) {
    const window = await chrome.windows.get(windowId).catch(() => null);
    if (!window) return { focused: false, error: "ボタンを押したウインドウが閉じられた" };
    if (window.focused) return { focused: true, waitedMs: Date.now() - start };
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  return { focused: false, waitedMs: limit };
}

// 結果は、ボタンを押したウインドウの、選択しないタブに出す。元のタブに戻れたかを目で確かめられるようにする。
function show(windowId, result) {
  console.log(result);
  const url = chrome.runtime.getURL("result.html") + "#" + encodeURIComponent(JSON.stringify(result));
  chrome.tabs.create({ windowId, url, active: false }).catch(() => chrome.tabs.create({ url, active: false }));
}
