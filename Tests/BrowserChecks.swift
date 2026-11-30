import Foundation

extension RoundTrip {
    /// オリジンの照合。項目のウェブサイトは完全一致でだけ照合し、要求のオリジンは正規の形に限る。
    static func checkLoginOrigin() {
        let page = LoginOrigin(request: "https://login.example.com")
        require(page?.text == "https://login.example.com", "正規の形の要求")
        for (website, request, match) in [
            ("https://Login.example.com:443/account", "https://login.example.com", true),
            ("https://example.com", "https://login.example.com", false),
            ("https://www.example.com", "https://example.com", false),
            ("https://login.example.com:8443", "https://login.example.com", false),
            ("https://login.example.com:8443/", "https://login.example.com:8443", true),
            ("https://login.example.com", "https://login.example.com.evil.test", false),
            ("https://例え.テスト/ログイン", "https://xn--r8jz45g.xn--zckzah", true),
            ("https://ＬＯＧＩＮ.example.com", "https://login.example.com", true),
        ] {
            guard let origin = LoginOrigin(request: request) else { fatalError("要求の解析：\(request)") }
            require((LoginOrigin(website: website) == origin) == match, "照合：\(website) と \(request)")
        }
        for website in ["http://login.example.com", "login.example.com", "//login.example.com", "https://user:pw@login.example.com",
                        "https://user@login.example.com", "https://login.example.com./", "https://log%69n.example.com",
                        "https://login.example.com\\@evil.test", "https://login.example.com\u{0}", "https://login\t.example.com",
                        "https://[::1]:8443", "https://login..example.com", "https://login.example.com:0", "https://login.example.com:70000",
                        "https://", "", "javascript:alert(1)", "https://login.example.com\u{7f}/",
                        "https://login.example.com:99999999999999999999/", "https://login.example.com:x/"] {
            require(LoginOrigin(website: website) == nil, "候補にしないウェブサイト：\(website)")
        }
        for request in ["https://login.example.com/", "https://Login.example.com", "https://login.example.com:443", "http://login.example.com",
                        "https://login.example.com:0443", "https://例え.テスト", "https://login.example.com/path", "https://login.example.com?x",
                        "https://user@login.example.com", "HTTPS://login.example.com", " https://login.example.com"] {
            require(LoginOrigin(request: request) == nil, "正規でない要求：\(request)")
        }
    }

    /// 照合と承認に使う保管庫。行 1 から順に、候補になる項目と、ならない項目を並べる。
    static func browserFixture() -> Data {
        func source(_ json: String) -> String { Data(json.utf8).base64EncodedString() }
        func login(_ user: String, _ pass: String) -> String {
            #"{"fields":[{"designation":"username","name":"u","value":"\#(user)"},{"designation":"password","name":"p","value":"\#(pass)"}],"notesPlain":""}"#
        }
        let lines = [
            #"{"kind":"header","schema":2}"#,
            // 1：Kagitaba で作ったログイン。既定のポートとパスは無視する
            #"{"kind":"item","status":"recovered","id":"A","vault_title":"甲","vault_url":"https://Login.example.com:443/account","vault_category":"webforms.WebForm","details":\#(login("alice", "pw-a"))}"#,
            // 2：移行した項目。vault_url がないので location で照合する
            #"{"kind":"item","status":"recovered","id":"B","source_base64":"\#(source(#"{"typeName":"webforms.WebForm","title":"乙","location":"https://login.example.com/x"}"#))","details":\#(login("bob", "pw-b"))}"#,
            // 3：利用者が空にした vault_url
            #"{"kind":"item","status":"recovered","id":"C","vault_url":"","source_base64":"\#(source(#"{"typeName":"webforms.WebForm","location":"https://login.example.com"}"#))","details":\#(login("carol", "pw-c"))}"#,
            // 4：ゴミ箱
            #"{"kind":"item","status":"recovered","id":"D","deleted":true,"vault_url":"https://login.example.com","vault_category":"webforms.WebForm","details":\#(login("dave", "pw-d"))}"#,
            // 5：削除状態を確定していない
            #"{"kind":"item","status":"recovered","id":"E","issues":["deletion_conflict"],"vault_url":"https://login.example.com","vault_category":"webforms.WebForm","details":\#(login("eve", "pw-e"))}"#,
            // 6：ログイン以外の種類
            #"{"kind":"item","status":"recovered","id":"F","vault_url":"https://login.example.com","vault_category":"securenotes.SecureNote","details":\#(login("frank", "pw-f"))}"#,
            // 7：パスワードの欄が二つ
            #"{"kind":"item","status":"recovered","id":"G","vault_url":"https://login.example.com","vault_category":"webforms.WebForm","details":{"fields":[{"designation":"username","value":"g"},{"designation":"password","value":"1"},{"name":"password","value":"2"}]}}"#,
            // 8：パスワードが空
            #"{"kind":"item","status":"recovered","id":"H","vault_url":"https://login.example.com","vault_category":"webforms.WebForm","details":\#(login("henry", ""))}"#,
            // 9：designation が空なので name で選ぶ
            #"{"kind":"item","status":"recovered","id":"I","vault_url":"https://login.example.com","vault_category":"webforms.WebForm","details":{"fields":[{"designation":"","name":"username","value":"ivy"},{"name":"password","value":"pw-i"}]}}"#,
            // 10：scheme のない古い項目
            #"{"kind":"item","status":"recovered","id":"J","source_base64":"\#(source(#"{"typeName":"webforms.WebForm","location":"login.example.com"}"#))","details":\#(login("judy", "pw-j"))}"#,
            // 11：墓標
            #"{"kind":"item","status":"recovered","id":"K","source_base64":"\#(source(#"{"typeName":"system.Tombstone","location":"https://login.example.com"}"#))","details":\#(login("ken", "pw-k"))}"#,
            // 12：救出に失敗した項目
            #"{"kind":"item","status":"unreadable","id":"L","vault_url":"https://login.example.com","vault_category":"webforms.WebForm","details":\#(login("lee", "pw-l"))}"#,
            // 13：値が文字列でない
            #"{"kind":"item","status":"recovered","id":"M","vault_url":"https://login.example.com","vault_category":"webforms.WebForm","details":{"fields":[{"designation":"username","value":"m"},{"designation":"password","value":12345}]}}"#,
            // 14：別のオリジン
            #"{"kind":"item","status":"recovered","id":"N","vault_url":"https://www.example.com","vault_category":"webforms.WebForm","details":\#(login("nina", "pw-n"))}"#,
            #"{"kind":"summary","summary":{}}"#,
        ]
        return Data(lines.joined(separator: "\n").utf8 + [10])
    }

    static func checkLoginCandidates() throws {
        let doc = try VaultDocument(browserFixture())
        let candidates = doc.loginCandidates(for: LoginOrigin(request: "https://login.example.com")!)
        require(candidates == [LoginCandidate(row: 1, uuid: "A", title: "甲", username: "alice"), LoginCandidate(row: 2, uuid: "B", title: "乙", username: "bob"),
                               LoginCandidate(row: 9, uuid: "I", title: "名称未設定", username: "ivy")], "候補：\(candidates)")
        require(doc.loginCredentials(1)! == ("alice", "pw-a") && doc.loginCredentials(9)! == ("ivy", "pw-i"), "ユーザー名とパスワード")
        require(doc.loginCandidates(for: LoginOrigin(request: "https://www.example.com")!).map(\.row) == [14], "別のオリジン")
        require(doc.loginCandidates(for: LoginOrigin(request: "https://none.example")!).isEmpty, "一致なし")
    }

    @MainActor
    final class FakeConnection: BrowserConnection {
        var replies: [BrowserReply] = []
        var closed = false
        func send(_ reply: BrowserReply) { replies.append(reply) }
        func close() { closed = true }
        var last: String? { replies.last?.status }
    }

    /// 本体の状態と承認の枠、失効を確かめる。通信の層と承認の画面は偽物に差し替える。
    @MainActor
    static func checkBrowserApproval(at file: URL, password: String) async throws {
        try VaultFile.write(try VaultCodec.transform(2, browserFixture(), Data(password.utf8)), to: file, expected: nil)
        // 同じ行番号に別のパスワードを持つ保管庫。保管庫の切り替えで、承認した保管庫と別の値を返さないことを確かめる。
        let switched = file.deletingLastPathComponent().appendingPathComponent("切り替え先.age")
        let otherFixture = Data(String(decoding: browserFixture(), as: UTF8.self).replacingOccurrences(of: "pw-a", with: "pw-z").utf8)
        try VaultFile.write(try VaultCodec.transform(2, otherFixture, Data(password.utf8)), to: switched, expected: nil)
        let session = VaultSession()
        var clock = ContinuousClock.now
        var timers: [@MainActor () -> Void] = []
        var shown: [ApprovalRequest] = []
        var answers: [@MainActor (Int?) -> Void] = []
        var dismissed = 0
        var idleChecks = 0
        var lockWhenChecked = false
        let approval = BrowserApproval(session: session, present: { request, done in
            shown.append(request)
            answers.append(done)
            return { dismissed += 1 }
        }, checkIdle: {
            idleChecks += 1
            if lockWhenChecked { session.lock() }
        }, now: { clock }, after: { _, action in timers.append(action) })
        func send(_ connection: FakeConnection, _ json: String) { approval.receive(Data(json.utf8), from: connection) }
        let r = "0123456789abcdef-_RQ"
        let prepare = #"{"v":1,"op":"prepare","r":"\#(r)","origin":"https://login.example.com"}"#
        let take = #"{"v":1,"op":"take","r":"\#(r)"}"#
        func open(_ target: URL = file) async throws {
            session.selectFile(target)
            session.unlock(password)
            while session.busy { try await Task.sleep(for: .milliseconds(10)) }
            require(session.readiness == .ready, "解錠")
        }
        /// 新しい接続で prepare を送り、承認の画面を出させる。
        func asking() -> FakeConnection {
            let connection = FakeConnection()
            send(connection, prepare)
            require(connection.replies.isEmpty && !connection.closed, "承認を待つあいだは応答しない")
            return connection
        }
        func approved(_ row: Int = 1) -> FakeConnection {
            let connection = asking()
            answers.last!(row)
            require(connection.replies == [BrowserReply(status: "approved", r: r)] && !connection.closed, "承認だけを返す")
            return connection
        }

        // 保管庫を開いていなければ locked。自動ロックの判定をその場で行う。
        var locked = FakeConnection()
        send(locked, prepare)
        require(locked.last == "locked" && locked.closed && idleChecks == 1 && shown.isEmpty, "ロック中")
        try await open()

        // 正常な入力。承認の画面には候補だけが出て、秘密は take でだけ返る。
        var connection = asking()
        require(shown.last?.origin.text == "https://login.example.com" && shown.last?.candidates.map(\.row) == [1, 2, 9], "承認の画面の候補")
        let rival = FakeConnection()
        send(rival, #"{"v":1,"op":"take","r":"\#(r)"}"#)
        require(rival.last == "bad_request" && shown.count == 1 && dismissed == 0, "承認を待つ要求に別の接続から take しても、元の要求は残る")
        let other = FakeConnection()
        send(other, prepare)
        require(other.last == "busy" && other.closed, "枠を取っているあいだの二件目")
        answers.last!(2)
        require(connection.last == "approved", "承認")
        let thief = FakeConnection()
        send(thief, take)
        require(thief.replies == [BrowserReply(status: "bad_request")], "承認済みの要求に別の接続から take")
        let waiting = FakeConnection()
        send(waiting, prepare)
        require(waiting.last == "busy", "承認済みで take を待つあいだの二件目")
        let checks = idleChecks
        send(connection, take)
        require(connection.replies.last == BrowserReply(status: "fill", r: r, username: "bob", password: "pw-b") && connection.closed, "入力")
        require(idleChecks == checks + 1, "take でも自動ロックを判定する")
        let again = FakeConnection()
        send(again, take)
        require(again.last == "bad_request" && again.replies.allSatisfy { $0.password == nil }, "二度目の take")

        // 候補にない行の承認と、取り消しは cancelled。
        connection = asking()
        answers.last!(4)
        require(connection.last == "cancelled" && connection.closed, "候補にない行")
        connection = asking()
        answers.last!(nil)
        require(connection.last == "cancelled", "取り消し")
        answers.last!(1)
        require(connection.replies.count == 1, "閉じたあとの承認の操作を捨てる")
        let staleAnswer = answers.last!
        let staleTimer = timers.last!
        connection = asking()
        staleAnswer(1)
        clock = clock.advanced(by: BrowserApproval.askLimit)
        staleTimer()
        require(connection.replies.isEmpty, "古い画面の操作とタイマーは新しい要求に効かない")
        clock = clock.advanced(by: .zero - BrowserApproval.askLimit)
        answers.last!(nil)

        // 期限を過ぎた承認の操作は、タイマーより先に届いても承認しない。
        connection = asking()
        clock = clock.advanced(by: BrowserApproval.askLimit)
        answers.last!(1)
        require(connection.last == "cancelled" && connection.replies.allSatisfy { $0.status != "approved" }, "期限を過ぎた承認の操作")

        // origin が null の prepare は、承認済みの接続でも take として扱わない。
        connection = approved()
        send(connection, #"{"v":1,"op":"prepare","r":"\#(r)","origin":null}"#)
        require(connection.last == "bad_request" && connection.replies.allSatisfy { $0.password == nil }, "origin が null の prepare")

        // 一致する項目がなくても画面を出して枠を取り、閉じるまで応答しない。
        let none = FakeConnection()
        send(none, #"{"v":1,"op":"prepare","r":"\#(r)","origin":"https://none.example"}"#)
        require(none.replies.isEmpty && shown.last?.candidates.isEmpty == true, "一致なしでも画面を出す")
        let blocked = FakeConnection()
        send(blocked, prepare)
        require(blocked.replies == [BrowserReply(status: "busy", r: r)] && blocked.closed, "一致なしでも枠を取る")
        answers.last!(nil)
        require(none.last == "cancelled", "一致なしも cancelled")

        // 承認を待つ期限。期限前のタイマーは何もしない。
        connection = asking()
        var before = dismissed
        timers.last!()
        require(connection.replies.isEmpty, "期限前")
        clock = clock.advanced(by: BrowserApproval.askLimit)
        timers.last!()
        require(connection.last == "cancelled" && connection.closed && dismissed == before + 1, "承認を待つ期限")

        // 承認から take までの期限。タイマーでも、take のときの判定でも失効する。
        connection = approved()
        clock = clock.advanced(by: BrowserApproval.takeLimit)
        timers.last!()
        require(connection.last == "stale" && connection.closed, "take を待つ期限（タイマー）")
        connection = approved()
        clock = clock.advanced(by: BrowserApproval.takeLimit)
        send(connection, take)
        require(connection.last == "stale" && connection.replies.allSatisfy { $0.password == nil }, "take を待つ期限（take のとき）")

        // ロックは、承認を待つ要求も承認済みの要求も失効させる。
        connection = asking()
        before = dismissed
        session.lock()
        require(connection.last == "cancelled" && dismissed == before + 1, "承認を待つあいだのロック")
        try await open()
        connection = approved()
        session.lock()
        try await open()
        require(connection.replies.map(\.status) == ["approved", "stale"] && connection.closed, "ロックしてすぐ解錠し直したとき")
        let leftover = FakeConnection()
        send(leftover, take)
        require(leftover.replies == [BrowserReply(status: "bad_request")], "解錠し直したあとに承認が残らない")

        // 保管庫の切り替えで失効し、切り替え先の同じ行の値を返さない。
        connection = approved()
        try await open(switched)
        require(connection.replies.map(\.status) == ["approved", "stale"], "保管庫の切り替え")
        connection = approved()
        send(connection, take)
        require(connection.replies.last?.password == "pw-z", "切り替え先の値")
        try await open()

        // 同じ場所への保存では失効しない。保存中の take は busy。
        connection = approved()
        session.save(asCopy: false)
        send(connection, take)
        require(connection.last == "busy", "保存中の take")
        while session.busy { try await Task.sleep(for: .milliseconds(10)) }
        connection = approved()
        session.save(asCopy: false)
        while session.busy { try await Task.sleep(for: .milliseconds(10)) }
        send(connection, take)
        require(connection.replies.last?.password == "pw-a", "保存のあとの take")

        // 承認のあとに編集の画面を開いていれば busy。
        connection = approved()
        session.selection = 1
        session.startEdit()
        send(connection, take)
        require(connection.last == "busy" && connection.replies.allSatisfy { $0.password == nil }, "承認のあとの編集の画面")
        session.draft = nil

        // 項目の変更（承認した項目より前の項目の削除を含む）で失効する。
        connection = approved(9)
        session.shelf = .trash
        session.selection = 4
        session.removeFromVault()
        require(connection.last == "stale", "前の項目の削除")
        require(session.document!.loginCandidates(for: LoginOrigin(request: "https://login.example.com")!).map(\.row) == [1, 2, 8], "行番号の振り直し")

        // 画面を隠すと失効し、隠しているあいだは locked。
        connection = approved()
        session.requestAutoLock()
        require(session.screenLocked && connection.last == "stale", "画面の隠し")
        locked = FakeConnection()
        send(locked, prepare)
        require(locked.last == "locked", "画面を隠しているあいだ")
        session.resume(password)
        require(session.readiness == .ready, "画面の復帰")

        // 自動ロックの期限を過ぎていれば、prepare でも take でもロックして locked。
        lockWhenChecked = true
        locked = FakeConnection()
        send(locked, prepare)
        require(locked.last == "locked" && session.document == nil, "prepare での自動ロック")
        lockWhenChecked = false
        try await open()
        connection = approved()
        lockWhenChecked = true
        send(connection, take)
        require(connection.last == "locked" && connection.replies.allSatisfy { $0.password == nil }, "take での自動ロック")
        lockWhenChecked = false
        try await open()

        // 編集の画面などを開いていれば busy。下書きを残して画面を隠したときは locked。
        session.selection = 1
        session.startEdit()
        let busy = FakeConnection()
        send(busy, prepare)
        require(busy.last == "busy", "編集の画面")
        session.requestAutoLock()
        let hidden = FakeConnection()
        send(hidden, prepare)
        require(session.screenLocked && hidden.last == "locked", "下書きを残して画面を隠したとき")
        session.resume(password)
        session.draft = nil

        // 連携を切ったときと接続の切断。切断では応答しない。
        connection = approved()
        approval.revoke()
        require(connection.last == "stale", "連携を切ったとき")
        connection = asking()
        before = dismissed
        approval.disconnected(connection)
        require(connection.replies.isEmpty && dismissed == before + 1, "接続の切断")
        connection = asking()
        approval.disconnected(connection)

        // 順序や形の合わないメッセージは bad_request で閉じ、その接続の承認を捨てる。
        connection = asking()
        send(connection, take)
        require(connection.last == "bad_request" && connection.closed, "承認の前の take")
        connection = asking()
        send(connection, prepare)
        require(connection.last == "bad_request", "同じ接続での二度目の prepare")
        connection = approved()
        send(connection, #"{"v":1,"op":"take","r":"ffffffffffffffffffff"}"#)
        require(connection.last == "bad_request" && connection.replies.allSatisfy { $0.password == nil }, "r の不一致")
        let late = FakeConnection()
        send(late, take)
        require(late.replies == [BrowserReply(status: "bad_request")], "承認の消えたあとの take")
        for bad in ["", "{", "[]", #"{"v":2,"op":"take","r":"\#(r)"}"#, #"{"v":true,"op":"take","r":"\#(r)"}"#,
                    #"{"v":1,"op":"take","r":"short"}"#, #"{"v":1,"op":"take","r":"0123456789abcdef/"}"#,
                    #"{"v":1,"op":"take","r":"\#(r)","origin":"https://login.example.com"}"#, #"{"v":1,"op":"prepare","r":"\#(r)"}"#,
                    #"{"v":1,"op":"fill","r":"\#(r)"}"#, #"{"v":1,"op":"prepare","r":"\#(r)","origin":"https://login.example.com/"}"#,
                    #"{"v":1,"op":"prepare","r":"\#(r)","origin":"https://login.example.com","extra":1}"#] {
            let connection = FakeConnection()
            send(connection, bad)
            require(connection.replies == [BrowserReply(status: "bad_request")] && connection.closed, "不正なメッセージ：\(bad)")
        }
        connection = approved()
        send(connection, take)
        require(connection.replies.last?.username == "alice", "不正なメッセージのあとも使える")
        session.lock()
    }
}
