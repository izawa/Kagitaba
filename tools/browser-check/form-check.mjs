// Chrome 拡張機能のフォームを調べるスクリプト（BrowserExtension/form.js）の確認。
// 実物の Chrome をヘッドレスで起動し、form.js を隔離された実行環境（Page.createIsolatedWorld）に入れて、
// 試験用のページで判定、入力、送信の見張りを確かめ、結果を1行ずつ出す。期待する結果は docs/manual-test.md の16節にある。
// 前もって tools/browser-check/setup.sh を実行し、python3 build/browser-check/server.py でページを出しておく。
// 使い方：node tools/browser-check/form-check.mjs
// 本体と拡張機能は使わないので、承認、ボタンの「!」の表示は確かめない。入力する値は架空である。
import { spawn } from "node:child_process";
import { readFileSync, mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const formJs = readFileSync(join(dirname(fileURLToPath(import.meta.url)), "../../BrowserExtension/form.js"), "utf8");
const port = 9333;
const profile = mkdtempSync(join(tmpdir(), "kagitaba-isolated-"));
const chrome = spawn("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", [
  "--headless=new", `--remote-debugging-port=${port}`, `--user-data-dir=${profile}`, "--no-first-run",
  "--ignore-certificate-errors", "about:blank",
], { stdio: "ignore" });
// 途中で終わっても、起動した Chrome を残さない。
process.on("exit", () => chrome.kill());
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function connect() {
  for (let i = 0; i < 50; i++) {
    try {
      const list = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
      const page = list.find((target) => target.type === "page");
      if (page) return page.webSocketDebuggerUrl;
    } catch {}
    await sleep(200);
  }
  throw new Error("Chrome につながりません");
}

const ws = new WebSocket(await connect());
await new Promise((resolve) => ws.addEventListener("open", resolve));
let seq = 0;
const waiting = new Map();
const events = [];
ws.addEventListener("message", (message) => {
  const data = JSON.parse(message.data);
  if (data.id && waiting.has(data.id)) {
    const { resolve, reject } = waiting.get(data.id);
    waiting.delete(data.id);
    data.error ? reject(new Error(JSON.stringify(data.error))) : resolve(data.result);
  } else if (data.method) events.push(data);
});
const send = (method, params = {}) => new Promise((resolve, reject) => {
  const id = ++seq;
  waiting.set(id, { resolve, reject });
  ws.send(JSON.stringify({ id, method, params }));
});

await send("Page.enable");
await send("Runtime.enable");
await send("Emulation.setFocusEmulationEnabled", { enabled: true });
const version = await send("Browser.getVersion");

async function open(path) {
  await send("Page.navigate", { url: `https://localhost:8443${path}` });
  await sleep(700);
  const { frameTree } = await send("Page.getFrameTree");
  const { executionContextId } = await send("Page.createIsolatedWorld", { frameId: frameTree.frame.id, worldName: "kagitaba-check" });
  const isolated = async (expression) => {
    const result = await send("Runtime.evaluate", { expression, contextId: executionContextId, returnByValue: true });
    if (result.exceptionDetails) throw new Error(result.exceptionDetails.exception?.description ?? "evaluate failed");
    return result.result.value;
  };
  const main = async (expression) => (await send("Runtime.evaluate", { expression, returnByValue: true })).result.value;
  // 隔離された実行環境には chrome.runtime がないので、知らせの回数を数える偽物を置く。
  await isolated(`globalThis.notes = 0; globalThis.chrome = { runtime: { sendMessage: () => { globalThis.notes++; return Promise.resolve(); } } }; ${formJs}; typeof kagitaba`);
  return { isolated, main };
}

async function clickButton(page) {
  const box = await page.main(`(() => { const b = document.querySelector("button").getBoundingClientRect(); return { x: b.left + b.width / 2, y: b.top + b.height / 2 }; })()`);
  for (const type of ["mousePressed", "mouseReleased"]) {
    await send("Input.dispatchMouseEvent", { type, x: box.x, y: box.y, button: "left", clickCount: 1 });
  }
}
async function pressReturn(page, selector) {
  await page.main(`document.querySelector(${JSON.stringify(selector)}).focus()`);
  const key = { key: "Enter", code: "Enter", windowsVirtualKeyCode: 13, nativeVirtualKeyCode: 13 };
  await send("Input.dispatchKeyEvent", { type: "keyDown", text: "\r", ...key });
  await send("Input.dispatchKeyEvent", { type: "keyUp", ...key });
}

async function check(name, path, { before, submit, fields } = {}) {
  const page = await open(path);
  if (before) await page.main(before);
  const probe = await page.isolated(`kagitaba.probe(location.origin, "t")`);
  const row = { name, probe: probe.ok ? probe.fields : `NG（${probe.reason}）` };
  if (probe.ok) {
    const fill = await page.isolated(`kagitaba.fill(location.origin, "t", "alice-test", ${fields === "username" ? "null" : '"kakuu-pass"'})`);
    row.fill = fill.ok ? "ok" : fill.reason;
    row.pageSeesValue = await page.main(`[...document.querySelectorAll("input")].map((i) => i.value.length).join("/")`);
    if (fill.ok && submit) {
      await submit(page);
      await sleep(700);
      // 文書が替わっていれば、隔離された実行環境も消えている。
      row.notes = await page.isolated("globalThis.notes").catch(() => "文書が替わった");
      const now = await send("Runtime.evaluate", { expression: `location.pathname + location.search + " | " + document.body.innerText.replace(/\\s+/g, " ").slice(-40)`, returnByValue: true });
      row.after = now.result.value;
    }
  }
  console.log(JSON.stringify(row));
}

console.log(version.product);
await check("POST のフォーム", "/", {});
await check("スクリプトが送信を処理する", "/script", { submit: clickButton });
await check("スクリプトなし、ボタン", "/script-broken", { submit: clickButton });
await check("スクリプトなし、Return", "/script-broken", { submit: (page) => pressReturn(page, "input[type=password]") });
await check("スクリプトなし、ページが先に window で止める", "/script-broken", {
  before: `addEventListener("submit", (event) => event.preventDefault())`, submit: clickButton });
await check("スクリプトなし、ページが先に window で見るだけ", "/script-broken", {
  before: `addEventListener("submit", (event) => { document.title = "page saw prevented=" + event.defaultPrevented; })`, submit: clickButton });
await check("name のない欄", "/script-unnamed", { submit: clickButton });
await check("送信ボタンのないユーザー名だけの欄、Return", "/script-username", { fields: "username", submit: (page) => pressReturn(page, "input") });
await check("直前に POST に変える", "/script-post", { submit: clickButton });
await check("伝播を止める（止められない場合）", "/script-stop", { submit: clickButton });
await check("GET と書いたフォーム", "/get", {});
await check("action だけを書いたフォーム", "/script-action", {});

ws.close();
process.exit(0);
