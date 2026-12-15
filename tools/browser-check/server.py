# Chrome 拡張機能の手作業の確認に使う HTTPS のページ（docs/manual-test.md の16節）。送信された内容は表示も記録もしない。
# 証明書は tools/browser-check/setup.sh が、このスクリプトを置いた build/browser-check/ に作る。
import http.server, ssl, sys, os
PAGE = """<!doctype html><html lang="ja"><head><meta charset="utf-8"><title>結合の確認</title>
<style>body{font:16px -apple-system,sans-serif;margin:40px}input{display:block;margin:8px 0 16px;font-size:16px;width:320px}</style></head>
<body><h1>結合の確認用のログインフォーム</h1>
<form method="post" action="/login">
<label>ユーザー名<input name="username" autocomplete="username"></label>
<label>パスワード<input name="password" type="password" autocomplete="current-password"></label>
<button type="submit">ログイン</button>
</form></body></html>"""
def page(title, body):
    return f"""<!doctype html><html lang="ja"><head><meta charset="utf-8"><title>{title}</title>
<style>body{{font:16px -apple-system,sans-serif;margin:40px}}input{{display:block;margin:8px 0 16px;font-size:16px;width:320px}}</style></head>
<body><h1>{title}</h1>{body}</body></html>"""

# 別の画面で尋ねるフォームと、入力してはいけないフォームの例（docs/manual-test.md の16節）。
PAGES = {
    "/step1": page("ユーザー名だけの画面", """<form method="post" action="/step2">
<label>ユーザー名<input name="username" autocomplete="username"></label><button type="submit">次へ</button></form>"""),
    "/step2": page("パスワードだけの画面", """<form method="post" action="/login">
<label>パスワード<input name="password" type="password" autocomplete="current-password"></label><button type="submit">ログイン</button></form>"""),
    "/otp": page("ワンタイムコードとパスワードの画面", """<form method="post" action="/login">
<label>確認コード<input name="code" autocomplete="one-time-code"></label>
<label>パスワード<input name="password" type="password" autocomplete="current-password"></label><button type="submit">ログイン</button></form>"""),
    "/search": page("検索窓だけの画面", """<form method="post" action="/search">
<label>検索<input name="q"></label><button type="submit">検索</button></form>"""),
    "/sandbox": page("CSP の sandbox で隔離した画面", """<form method="post" action="https://localhost:8443/login">
<label>ユーザー名<input name="username" autocomplete="username"></label>
<label>パスワード<input name="password" type="password" autocomplete="current-password"></label><button type="submit">ログイン</button></form>
<p id="origin"></p><script>document.getElementById("origin").textContent = "この文書のオリジン：" + window.origin;</script>"""),
}

# method も action も書いていないフォームの例（docs/manual-test.md の16節）。ページのスクリプトが送信するサイトの形である。
NAMED = """<label>ユーザー名<input name="username" autocomplete="username"></label>
<label>パスワード<input name="password" type="password" autocomplete="current-password"></label>"""
HANDLED = """<p id="result"></p><script>document.querySelector("form").addEventListener("submit", (event) => {
  event.preventDefault();
  document.getElementById("result").textContent = "ページのスクリプトが送信を処理しました";
});</script>"""
PAGES.update({
    "/script": page("スクリプトが送信するフォーム", f"<form>{NAMED}<button>ログイン</button></form>{HANDLED}"),
    "/script-broken": page("スクリプトが動かなかったフォーム", f"<form>{NAMED}<button>ログイン</button></form>"),
    "/script-unnamed": page("欄に name がないフォーム", """<form><label>ユーザー名<input autocomplete="username"></label>
<label>パスワード<input type="password" autocomplete="current-password"></label><button>ログイン</button></form>"""),
    "/script-username": page("送信ボタンのない、ユーザー名だけの画面",
                             """<form><label>ユーザー名<input name="username" autocomplete="username"></label></form>"""),
    "/script-post": page("送信の直前に POST に変えるフォーム", f"""<form>{NAMED}<button>ログイン</button></form>
<script>document.querySelector("form").addEventListener("submit", (event) => {{ event.target.method = "post"; }});</script>"""),
    "/script-stop": page("伝播を止めて、そのまま送信するフォーム", f"""<form>{NAMED}<button>ログイン</button></form>
<script>document.querySelector("form").addEventListener("submit", (event) => event.stopPropagation());</script>"""),
    "/get": page("GET と書いたフォーム", f'<form method="get">{NAMED}<button>ログイン</button></form>'),
    "/script-action": page("action だけを書いたフォーム", f'<form action="/login">{NAMED}<button>ログイン</button></form>'),
})
# 文書を不透明なオリジンで動かすページ。URL のオリジンは同じでも、拡張機能は入力しない。
SANDBOXED = {"/sandbox"}

class Handler(http.server.BaseHTTPRequestHandler):
    def send(self, body, sandbox=False):
        data = body.encode()
        self.send_response(200)
        if sandbox:
            self.send_header("Content-Security-Policy", "sandbox allow-scripts allow-forms")
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)
    def do_GET(self):
        # GET で送信されたフォームの値（クエリ）は読まない。同じページを返すので、アドレスバーで URL を確かめられる。
        path = self.path.split("?")[0]
        self.send(PAGES.get(path, PAGE), sandbox=path in SANDBOXED)
    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        # ユーザー名だけの画面の「次へ」は、パスワードだけの画面を返す。
        if self.path == "/step2":
            return self.send(PAGES["/step2"])
        self.send("<!doctype html><meta charset=utf-8><p>送信を受け取りました（内容は表示しません）。</p>")
    def log_message(self, *args):
        pass
here = os.path.dirname(os.path.abspath(__file__))
server = http.server.ThreadingHTTPServer(("127.0.0.1", 8443), Handler)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(os.path.join(here, "cert.pem"), os.path.join(here, "key.pem"))
server.socket = context.wrap_socket(server.socket, server_side=True)
server.serve_forever()
