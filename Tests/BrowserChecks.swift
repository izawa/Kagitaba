import AppKit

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
            // 2：移行した項目で、ウェブサイトを Kagitaba で書き直したもの（vault_url があるので照合する）
            #"{"kind":"item","status":"recovered","id":"B","vault_url":"https://login.example.com/x","source_base64":"\#(source(#"{"typeName":"webforms.WebForm","title":"乙","location":"https://legacy.example.com/x"}"#))","details":\#(login("bob", "pw-b"))}"#,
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
            // 15：移行した項目で、ウェブサイトが移行元のデータの location だけにある。照合には使わず、加える先として勧める
            #"{"kind":"item","status":"recovered","id":"O","source_base64":"\#(source(#"{"typeName":"webforms.WebForm","title":"丁","location":"https://login.example.com/y"}"#))","details":\#(login("olga", "pw-o"))}"#,
            // 16：以前の版でほかの欄を編集し、location がそのまま vault_url に写った項目。確かめた証拠にならないので照合に使わない
            #"{"kind":"item","status":"recovered","id":"P","vault_url":"https://login.example.com/w","source_base64":"\#(source(#"{"typeName":"webforms.WebForm","title":"戊","location":"https://login.example.com/w"}"#))","details":\#(login("paul", "pw-p"))}"#,
            // 17：書いた印だけがあり vault_url がない。表示は location になるが、照合には使わない（加える先として勧める）
            #"{"kind":"item","status":"recovered","id":"Q","vault_url_confirmed":true,"source_base64":"\#(source(#"{"typeName":"webforms.WebForm","title":"己","location":"https://login.example.com/q"}"#))","details":\#(login("quinn", "pw-q"))}"#,
            #"{"kind":"summary","summary":{}}"#,
        ]
        return Data(lines.joined(separator: "\n").utf8 + [10])
    }

    static func checkLoginCandidates() throws {
        let doc = try VaultDocument(browserFixture())
        let candidates = doc.loginCandidates(for: LoginOrigin(request: "https://login.example.com")!)
        require(candidates == [LoginCandidate(row: 1, uuid: "A", title: "甲", username: "alice", website: "https://Login.example.com:443/account"),
                               LoginCandidate(row: 2, uuid: "B", title: "乙", username: "bob", website: "https://login.example.com/x"),
                               LoginCandidate(row: 9, uuid: "I", title: "名称未設定", username: "ivy", website: "https://login.example.com")], "候補：\(candidates)")
        require(doc.loginCredentials(1)! == ("alice", "pw-a") && doc.loginCredentials(9)! == ("ivy", "pw-i"), "ユーザー名とパスワード")
        require(doc.loginCandidates(for: LoginOrigin(request: "https://www.example.com")!).map(\.row) == [14], "別のオリジン")
        require(doc.loginCandidates(for: LoginOrigin(request: "https://none.example")!).isEmpty, "一致なし")
        require(doc.unverifiedMatches(for: LoginOrigin(request: "https://login.example.com")!).map(\.row) == [15, 16, 17], "移行元のデータだけで一致する項目")
        // ウェブサイトを変えない編集では確かめた扱いにせず、変えたときだけ照合に使う。
        var edited = doc
        try edited.change(15, .init(title: "丁（編集）"))
        require(edited.unverifiedMatches(for: LoginOrigin(request: "https://login.example.com")!).map(\.row) == [15, 16, 17], "ウェブサイトを変えない編集で確かめた扱いにした")
        // 利用者が移行元と同じ値をウェブサイトに書いても、書いた印があれば照合に使う。
        var restored = doc
        try restored.change(16, .init(website: "https://login.example.com/w"))
        let restoredAgain = try VaultDocument(restored.serialized())
        require(restoredAgain.loginCandidates(for: LoginOrigin(request: "https://login.example.com")!).map(\.row) == [1, 2, 9, 16], "書いた印のある項目を照合する")
        try edited.change(15, .init(website: "https://login.example.com/z"))
        require(edited.unverifiedMatches(for: LoginOrigin(request: "https://login.example.com")!).map(\.row) == [16, 17] &&
                edited.loginCandidates(for: LoginOrigin(request: "https://login.example.com")!).map(\.row) == [1, 2, 9, 15], "ウェブサイトを書いた項目を照合する")
        let reloaded = try VaultDocument(edited.serialized())
        require(reloaded.loginCandidates(for: LoginOrigin(request: "https://login.example.com")!).map(\.row) == [1, 2, 9, 15], "書いたウェブサイトを読み直しても照合する")
    }

    /// 編集の下書きは、ウェブサイトを変えたときだけ書く。
    @MainActor
    static func checkDraftWebsite() {
        let draft = Draft(row: 15, title: "丁", website: "https://login.example.com/y", details: "{}", rawMode: true)
        require(draft.changes.website == nil, "変えていないウェブサイトを書いた")
        draft.website = "https://login.example.com/z"
        require(draft.changes.website == "https://login.example.com/z", "変えたウェブサイトを書かない")
    }

    @MainActor
    final class FakeConnection: BrowserConnection {
        var replies: [BrowserReply] = []
        var closed = false
        func send(_ reply: BrowserReply) -> Bool { replies.append(reply); return true }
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
        var rawAnswers: [@MainActor (ApprovalAnswer) -> Bool] = []
        var dismissed = 0
        var idleChecks = 0
        var lockWhenChecked = false
        var broughtForward = 0
        let approval = BrowserApproval(session: session, present: { request, done in
            shown.append(request)
            rawAnswers.append(done)
            answers.append { row in _ = done(row.map { .approve(row: $0) } ?? .cancel) }
            return { dismissed += 1 }
        }, checkIdle: {
            idleChecks += 1
            if lockWhenChecked { session.lock() }
        }, bringForward: { broughtForward += 1 }, now: { clock }, after: { _, action in timers.append(action) })
        func send(_ connection: FakeConnection, _ json: String) { approval.receive(Data(json.utf8), from: connection) }
        let r = "0123456789abcdef-_RQ"
        func prepareFor(_ origin: String, _ fields: String = "both") -> String {
            #"{"v":2,"op":"prepare","r":"\#(r)","origin":"\#(origin)","fields":"\#(fields)"}"#
        }
        let prepare = prepareFor("https://login.example.com")
        let take = #"{"v":2,"op":"take","r":"\#(r)"}"#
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
        send(rival, take)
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
        send(connection, #"{"v":2,"op":"prepare","r":"\#(r)","origin":null,"fields":"both"}"#)
        require(connection.last == "bad_request" && connection.replies.allSatisfy { $0.password == nil }, "origin が null の prepare")

        // 一致する項目がなくても画面を出して枠を取り、閉じるまで応答しない。
        let none = FakeConnection()
        send(none, prepareFor("https://none.example"))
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
        send(connection, #"{"v":2,"op":"take","r":"ffffffffffffffffffff"}"#)
        require(connection.last == "bad_request" && connection.replies.allSatisfy { $0.password == nil }, "r の不一致")
        let late = FakeConnection()
        send(late, take)
        require(late.replies == [BrowserReply(status: "bad_request")], "承認の消えたあとの take")
        for bad in ["", "{", "[]", #"{"v":2,"op":"take","r":"\#(r)"}"#, #"{"v":true,"op":"take","r":"\#(r)"}"#,
                    #"{"v":2,"op":"take","r":"short"}"#, #"{"v":2,"op":"take","r":"0123456789abcdef/"}"#,
                    #"{"v":2,"op":"take","r":"\#(r)","origin":"https://login.example.com"}"#, #"{"v":2,"op":"prepare","r":"\#(r)","fields":"both"}"#,
                    #"{"v":2,"op":"fill","r":"\#(r)"}"#, prepareFor("https://login.example.com/"),
                    #"{"v":2,"op":"prepare","r":"\#(r)","origin":"https://login.example.com","fields":"both","extra":1}"#,
                    #"{"v":1,"op":"prepare","r":"\#(r)","origin":"https://login.example.com","fields":"both"}"#,
                    #"{"v":1,"op":"prepare","r":"\#(r)","origin":"https://login.example.com"}"#,
                    prepareFor("https://login.example.com", "all"), #"{"v":2,"op":"prepare","r":"\#(r)","origin":"https://login.example.com"}"#,
                    #"{"v":2,"op":"take","r":"\#(r)","fields":"both"}"#] {
            let connection = FakeConnection()
            send(connection, bad)
            require(connection.replies == [BrowserReply(status: "bad_request")] && connection.closed, "不正なメッセージ：\(bad)")
        }
        connection = approved()
        send(connection, take)
        require(connection.replies.last?.username == "alice", "不正なメッセージのあとも使える")

        // 別の画面で尋ねるフォーム。承認した欄の値だけを返し、画面にも何を入力するかを示す。
        for (fields, wantsUser, wantsPass) in [("username", true, false), ("password", false, true), ("both", true, true)] {
            let single = FakeConnection()
            send(single, prepareFor("https://login.example.com", fields))
            require(shown.last?.fields == LoginFields(rawValue: fields), "\(fields) を画面に示す")
            answers.last!(2)
            send(single, take)
            let filled = single.replies.last
            require(filled?.status == "fill" && (filled?.username != nil) == wantsUser && (filled?.password != nil) == wantsPass, "\(fields) の値だけを返す")
            require(wantsUser ? filled?.username == "bob" : true, "\(fields) のユーザー名")
        }

        // 前回 take で返した項目を、次の承認の画面で最初から選んでおく。世代が変わったら忘れる。
        connection = asking()
        require(shown.last?.preselected == 2, "前回の項目を選んでおく")
        answers.last!(nil)
        let other2 = FakeConnection()
        send(other2, prepareFor("https://www.example.com"))
        require(shown.last?.preselected == nil, "別のオリジンには引き継がない")
        answers.last!(nil)
        session.lock()
        try await open()
        connection = asking()
        require(shown.last?.preselected == nil, "ロックしたら忘れる")
        answers.last!(nil)

        // 一致しなかったオリジンを項目に加える。要求は取り消しになり、秘密は渡らない。次の要求で候補になる。
        let unknown = FakeConnection()
        send(unknown, prepareFor("https://none.example"))
        require(shown.last?.candidates.isEmpty == true && shown.last?.loadAddable().map(\.row) == [1, 2, 3, 9, 10, 14, 15, 16, 17], "加える先として選べる項目（ウェブサイトは問わない）")
        require(rawAnswers.last!(.addOrigin(row: 4, uuid: "D")) == false && unknown.last == "cancelled" && unknown.closed, "選べない行には加えない")
        require(session.document!.entries.allSatisfy { $0.loginOrigins.isEmpty } && !session.dirty, "選べない行では保管庫を変えない")
        let adding = FakeConnection()
        send(adding, prepareFor("https://none.example"))
        let beforeAdd = dismissed
        require(rawAnswers.last!(.addOrigin(row: 14, uuid: "N")), "項目に加える")
        // 前の失敗の結果の画面は保管庫が変わったときに閉じ（+1）、今回の結果の画面は残す。
        require(dismissed == beforeAdd + 1, "加えたあとも結果の画面は残す")
        require(adding.replies == [BrowserReply(status: "cancelled", r: r)] && adding.closed, "加えたら取り消しで閉じる")
        require(session.dirty && session.document!.entries.first { $0.id == 14 }?.loginOrigins == ["https://none.example"], "項目のログイン先")
        let retry = FakeConnection()
        send(retry, prepareFor("https://none.example"))
        require(shown.last?.candidates.map(\.row) == [14] && shown.last?.loadAddable().isEmpty == true, "加えたオリジンで候補になる")
        answers.last!(14)
        send(retry, take)
        require(retry.replies.last?.username == "nina", "加えたオリジンで入力する")
        // 一致する項目があっても、移行元のデータで一致する確かめていない項目があれば、勧めて加えられるようにする。
        let mixed = FakeConnection()
        send(mixed, prepareFor("https://login.example.com"))
        require(shown.last?.candidates.map(\.row) == [1, 2, 9] && shown.last?.suggested == [15, 16, 17], "候補と勧める項目")
        require(shown.last?.loadAddable().map(\.row) == [15, 16, 17], "候補があるときは勧めた項目にだけ加えられる")
        require(rawAnswers.last!(.addOrigin(row: 14, uuid: "N")) == false && mixed.last == "cancelled" && session.document!.entries.first { $0.id == 14 }?.loginOrigins == ["https://none.example"], "勧めていない項目に加えた")
        send(mixed, prepareFor("https://login.example.com"))
        require(rawAnswers.last!(.addOrigin(row: 15, uuid: "O")) && mixed.last == "cancelled", "候補があっても確かめていない項目に加える")
        let confirmed = FakeConnection()
        send(confirmed, prepareFor("https://login.example.com"))
        require(shown.last?.candidates.map(\.row) == [1, 2, 9, 15] && shown.last?.suggested == [16, 17], "加えた項目が候補になる")
        answers.last!(nil)
        // 勧める項目がなく、一致する項目があるときは加えられない。
        // このオリジンをウェブサイトにした新しい項目の下書きを開く。要求は取り消しになり、秘密は渡らない。保管庫は適用するまで変わらない。
        let creating = FakeConnection()
        send(creating, prepareFor("https://new.example:8443"))
        let entriesBefore = session.document!.entries.count
        let dismissedBefore = dismissed
        let createAnswer = rawAnswers.last!
        require(createAnswer(.createItem) && creating.replies == [BrowserReply(status: "cancelled", r: r)] && creating.closed, "新しい項目の下書きを開く")
        require(session.draft?.row == nil && session.draft?.title == "new.example" && session.draft?.website == "https://new.example:8443" &&
                broughtForward == 1 && session.document!.entries.count == entriesBefore, "下書きの中身と前に出すこと")
        require(dismissed == dismissedBefore + 1, "前の結果の画面を閉じる")
        require(createAnswer(.createItem) == false && broughtForward == 1, "二度目の答えで下書きを開き直した")
        // 下書きを開いているあいだは、新しい要求が来ても作らない。
        let whileDrafting = FakeConnection()
        send(whileDrafting, prepareFor("https://new.example:8443"))
        require(whileDrafting.last == "busy" && whileDrafting.closed, "下書きのあいだの要求")
        // ユーザー名とパスワードを入れて適用すると、そのオリジンの候補になる。
        let newDraft = session.draft!
        // ログインの雛形は、ユーザー名、パスワードの順に欄が並ぶ。
        newDraft.fields[0].value = "nora"
        newDraft.fields[1].value = "pw-new"
        try session.apply(newDraft)
        require(session.document!.loginCandidates(for: LoginOrigin(request: "https://new.example:8443")!).map(\.username) == ["nora"], "作った項目が候補になる")
        // 保管庫を開いていても、画面を隠しているときは作らない。
        let whileHidden = FakeConnection()
        send(whileHidden, prepareFor("https://new.example:8443"))
        let hiddenAnswer = rawAnswers.last!
        session.requestAutoLock()
        require(hiddenAnswer(.createItem) == false && session.draft == nil && broughtForward == 1, "隠した画面のときに作った")
        session.resume(password)
        let matched = FakeConnection()
        send(matched, prepareFor("https://www.example.com"))
        require(shown.last?.suggested.isEmpty == true, "勧める項目がない")
        require(rawAnswers.last!(.addOrigin(row: 1, uuid: "A")) == false && matched.last == "cancelled" && session.document!.entries.first { $0.id == 1 }?.loginOrigins.isEmpty == true, "一致する項目があるときに加えた")
        let expired = FakeConnection()
        send(expired, prepareFor("https://late.example"))
        clock = clock.advanced(by: BrowserApproval.askLimit)
        require(rawAnswers.last!(.addOrigin(row: 1, uuid: "A")) == false && expired.last == "cancelled", "期限を過ぎたら加えない")
        require(rawAnswers.last!(.addOrigin(row: 1, uuid: "A")) == false, "閉じたあとの追加の操作")
        require(session.document!.entries.first { $0.id == 1 }?.loginOrigins.isEmpty == true, "期限を過ぎたら保管庫を変えない")

        // 加えたあとの結果の画面は、ロックで閉じる。ロックしたあとに古い画面から届いた追加の操作は、保管庫を変えない。
        let lingeringAdd = FakeConnection()
        send(lingeringAdd, prepareFor("https://lingering.example"))
        let staleAdd = rawAnswers.last!
        require(staleAdd(.addOrigin(row: 1, uuid: "A")), "結果の画面を残す追加")
        let beforeLock = dismissed
        session.save(asCopy: false)
        while session.busy { try await Task.sleep(for: .milliseconds(10)) }
        session.lock()
        require(dismissed == beforeLock + 1, "ロックで結果の画面を閉じる")
        require(staleAdd(.addOrigin(row: 2, uuid: "B")) == false, "ロックしたあとの古い追加の操作")
        try await open()
        require(session.document!.entries.first { $0.id == 14 }?.loginOrigins == ["https://none.example"] &&
                session.document!.entries.first { $0.id == 1 }?.loginOrigins == ["https://lingering.example"] &&
                session.document!.entries.first { $0.id == 2 }?.loginOrigins.isEmpty == true, "暗号化して保存し、開き直しても残る")

        // 承認の枠を使う前にロックしたら、その画面から届いた追加の操作は保管庫を変えない。
        let unused = FakeConnection()
        send(unused, prepareFor("https://unused.example"))
        let unusedAdd = rawAnswers.last!
        session.lock()
        require(unused.last == "cancelled", "ロックで失効する")
        try await open()
        require(unusedAdd(.addOrigin(row: 2, uuid: "B")) == false &&
                session.document!.entries.first { $0.id == 2 }?.loginOrigins.isEmpty == true && !session.dirty, "失効したあとの初めての追加の操作")

        // 連携を切り直すと、前回選んだ項目を忘れる。
        connection = approved(9)
        send(connection, take)
        connection = asking()
        require(shown.last?.preselected == 9, "前回の項目")
        answers.last!(nil)
        approval.reset()
        connection = asking()
        require(shown.last?.preselected == nil, "連携を切り直したら忘れる")
        answers.last!(nil)

        // 加えたログイン先は保存して読み直しても残り、編集画面で消せる。
        let saved = try VaultDocument(session.document!.serialized())
        require(saved.entries.first { $0.id == 14 }?.loginOrigins == ["https://none.example"], "加えたログイン先を保存する")
        let draft = Draft(row: 14, title: "N", website: "https://www.example.com", details: try saved.details(14), rawMode: false,
                          loginOrigins: ["https://none.example"])
        require(draft.changes.loginOrigins == nil, "変えなければ書かない")
        draft.removeLoginOrigin("https://none.example")
        var edited = saved
        try edited.change(14, draft.changes)
        let rewritten = try edited.serialized()
        let reread = try VaultDocument(rewritten)
        require(reread.entries.first { $0.id == 14 }?.loginOrigins.isEmpty == true &&
                !String(decoding: rewritten, as: UTF8.self).components(separatedBy: "\n")[14].contains("vault_login_origins"), "消したらキーも消す")
        session.lock()
    }

    /// 項目のログイン先（vault_login_origins）の読み書き。壊れた値は黙って上書きしない。
    static func checkLoginOrigins() throws {
        func document(_ extra: String) throws -> VaultDocument {
            let row = #"{"kind":"item","status":"recovered","id":"X","vault_url":"https://www.example.com","vault_category":"webforms.WebForm",\#(extra)"details":{"fields":[{"designation":"username","value":"u"},{"designation":"password","value":"p"}]}}"#
            return try VaultDocument(Data(([#"{"kind":"header","schema":2}"#, row, #"{"kind":"summary"}"#]).joined(separator: "\n").utf8 + [10]))
        }
        let login = LoginOrigin(request: "https://login.example.com")!
        let tagged = try document(#""vault_login_origins":["https://login.example.com"],"#)
        require(tagged.loginCandidates(for: login).map(\.row) == [1], "加えたログイン先で照合する")
        require(tagged.loginCandidates(for: LoginOrigin(request: "https://www.example.com")!).map(\.row) == [1], "ウェブサイトでも照合する")
        require(tagged.loginCandidates(for: LoginOrigin(request: "https://example.com")!).isEmpty, "完全一致だけ")
        let many = (0..<VaultDocument.loginOriginLimit).map { #""https://h\#($0).example""# }.joined(separator: ",")
        var full = try document(#""vault_login_origins":[\#(many)],"#)
        require(full.loginItemsForAdding().isEmpty && full.loginCandidates(for: LoginOrigin(request: "https://h3.example")!).map(\.row) == [1],
                "上限に達した項目は追加先に出さないが、照合には使う")
        try full.change(1, .init(loginOrigins: Array(full.entries[0].loginOrigins.dropFirst())))
        require(full.entries[0].loginOrigins.count == VaultDocument.loginOriginLimit - 1, "上限に達した一覧から減らせる")
        var broken = try document(#""vault_login_origins":"https://login.example.com","#)
        require(broken.entries[0].loginOriginsBroken && broken.loginCandidates(for: login).isEmpty && broken.loginItemsForAdding().isEmpty, "壊れた値")
        let before = try broken.serialized()
        do { try broken.change(1, .init(loginOrigins: ["https://login.example.com"])); fatalError("壊れた値を上書きした") } catch {}
        require(try broken.serialized() == before, "壊れた値の行を変えない")
        try broken.change(1, .init(title: "題"))
        require(String(decoding: try broken.serialized(), as: UTF8.self).contains(#""vault_login_origins":"https://login.example.com""#), "ほかの編集で壊れた値を残す")
    }
}

extension RoundTrip {
    /// 本体の起動直後、Chrome の要求で既定の保管庫を Touch ID で開いてから承認を求める。
    @MainActor
    static func checkBrowserAutoOpen(at file: URL, password: String) async throws {
        try VaultFile.write(try VaultCodec.transform(2, browserFixture(), Data(password.utf8)), to: file, expected: nil)
        let biometrics = FakeBiometrics()
        let fake = FakeEnrollments()
        fake.records[file.path] = EnrolledPassphrase(passphrase: Data(password.utf8), enteredAt: Date())
        var frontmost = true
        var target: URL? = file
        var timers: [@MainActor () -> Void] = []
        var clock = ContinuousClock.now
        var shown: [ApprovalRequest] = []
        func make(_ session: VaultSession) -> BrowserApproval {
            BrowserApproval(session: session, present: { request, _ in shown.append(request); return {} }, checkIdle: {},
                            autoOpenTarget: { target }, frontmostBrowser: { frontmost ? NSRunningApplication.current : nil },
                            now: { clock }, after: { _, action in timers.append(action) })
        }
        let r = "0123456789abcdef-_RQ"
        let prepare = Data(#"{"v":2,"op":"prepare","r":"\#(r)","origin":"https://login.example.com","fields":"both"}"#.utf8)
        /// 確かめたい結果が出るまで待つ（最大10秒）。
        func waitUntil(_ done: () -> Bool) async throws {
            for _ in 0..<1000 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        }

        // 起動したばかりで保管庫を選んでいなければ、要求を保留して Touch ID で開き、開けたら承認を求める。
        let session = VaultSession(biometrics: biometrics.gate, enrollments: fake.gate)
        let approval = make(session)
        let first = FakeConnection()
        approval.receive(prepare, from: first)
        require(first.replies.isEmpty && session.url == file && session.verifyingBiometrics && fake.attempts.count == 1, "要求を保留して照合を始める")
        // 保留中のほかの要求は busy。
        let other = FakeConnection()
        approval.receive(prepare, from: other)
        require(other.last == "busy", "保留中のほかの要求")
        try await fake.answer(0, .verified(()), completion: nil)
        try await waitUntil { !shown.isEmpty }
        require(session.document != nil && first.replies.isEmpty && shown.last?.candidates.map(\.row) == [1, 2, 9], "開いたら承認を求める")
        // 自動ロックで閉じたあとは、もう一度 Touch ID で開いて承認を求める。
        session.requestAutoLock()
        require(session.document == nil, "自動ロック")
        let afterAutoLock = FakeConnection()
        let shownBefore = shown.count
        approval.receive(prepare, from: afterAutoLock)
        require(afterAutoLock.replies.isEmpty && session.verifyingBiometrics && fake.attempts.count == 2, "自動ロックのあとに照合を始める")
        try await fake.answer(1, .verified(()), completion: nil)
        try await waitUntil { shown.count > shownBefore }
        require(session.document != nil && session.url == file, "自動ロックのあとに開いて承認を求める")
        // 手動でロックしたあとは、自動では開かない。
        session.lock()
        let afterLock = FakeConnection()
        approval.receive(prepare, from: afterLock)
        require(afterLock.last == "locked" && fake.attempts.count == 2, "手動のロックのあとに自動で開いた")
        // 自動ロックのあとでも、ほかの保管庫に切り替えていれば開かない。
        session.unlock(password)
        try await waitUntil { session.document != nil }
        session.requestAutoLock()
        session.selectFile(file.deletingLastPathComponent().appendingPathComponent("切り替えた別の保管庫.age"))
        let afterSwitch = FakeConnection()
        approval.receive(prepare, from: afterSwitch)
        require(afterSwitch.last == "locked" && fake.attempts.count == 2, "切り替えたあとに自動で開いた")

        // 照合を取り消したら locked を返し、保管庫は開かない。
        let cancelling = VaultSession(biometrics: biometrics.gate, enrollments: fake.gate)
        let cancelApproval = make(cancelling)
        let declined = FakeConnection()
        cancelApproval.receive(prepare, from: declined)
        try await fake.answer(2, .cancelled, completion: nil)
        try await waitUntil { declined.last != nil }
        require(declined.last == "locked" && cancelling.document == nil, "取り消したら locked")
        // 取り消したあとは、次の要求では自動で開かない（身に覚えのない要求を繰り返させない）。
        let again = FakeConnection()
        let attemptsAfterCancel = fake.attempts.count
        cancelApproval.receive(prepare, from: again)
        require(again.last == "locked" && fake.attempts.count == attemptsAfterCancel, "取り消したあとに自動で開いた")

        // 照合中に接続が切れたら、照合を取り消し、遅れて成功しても開かない。
        let dropping = VaultSession(biometrics: biometrics.gate, enrollments: fake.gate)
        let dropApproval = make(dropping)
        let dropped = FakeConnection()
        dropApproval.receive(prepare, from: dropped)
        dropApproval.disconnected(dropped)
        require(fake.attempts[3].cancelled && !dropping.verifyingBiometrics, "切断で照合を取り消す")
        try await fake.answer(3, .verified(()), completion: nil)
        // 取り消した照合の遅れた成功が、もし復号を始めていても終わるまで待つ。
        try await Task.sleep(for: .milliseconds(50))
        try await waitUntil { !dropping.busy && !dropping.verifyingBiometrics }
        require(dropping.document == nil && dropped.replies.isEmpty, "切断のあとに開いた")
        // 切断は利用者の判断ではないので、次の要求ではまた自動で開く。
        let retry = FakeConnection()
        let attemptsAfterDrop = fake.attempts.count
        dropApproval.receive(prepare, from: retry)
        require(retry.replies.isEmpty && fake.attempts.count == attemptsAfterDrop + 1, "切断のあとに自動で開けない")
        dropApproval.disconnected(retry)

        // 期限までに開けなければ、照合を取り消して locked を返す。
        let slow = VaultSession(biometrics: biometrics.gate, enrollments: fake.gate)
        timers = []
        let slowApproval = make(slow)
        let late = FakeConnection()
        slowApproval.receive(prepare, from: late)
        clock = clock.advanced(by: BrowserApproval.askLimit)
        timers.forEach { $0() }
        require(late.last == "locked" && fake.attempts[5].cancelled && slow.document == nil, "期限切れで locked")

        // 連携を切ったら、保留中の照合を取り消して locked を返す。遅れて成功しても開かない。
        let stopping = VaultSession(biometrics: biometrics.gate, enrollments: fake.gate)
        let stopApproval = make(stopping)
        let stopped = FakeConnection()
        stopApproval.receive(prepare, from: stopped)
        stopApproval.cancelPending()
        require(stopped.last == "locked" && fake.attempts[6].cancelled, "連携を切ったら取り消す")
        try await fake.answer(6, .verified(()), completion: nil)
        try await Task.sleep(for: .milliseconds(50))
        try await waitUntil { !stopping.busy && !stopping.verifyingBiometrics }
        require(stopping.document == nil, "連携を切ったあとに開いた")

        // 利用者が別の保管庫に切り替えたあとに接続が切れても、利用者の操作は取り消さない。
        let switching = VaultSession(biometrics: biometrics.gate, enrollments: fake.gate)
        let switchApproval = make(switching)
        let switchedAway = FakeConnection()
        switchApproval.receive(prepare, from: switchedAway)
        let elsewhere = file.deletingLastPathComponent().appendingPathComponent("切り替えた先.age")
        switching.selectFile(elsewhere)
        let locksAfterSwitch = switching.lockRequests
        switchApproval.disconnected(switchedAway)
        require(switching.lockRequests == locksAfterSwitch && switching.url == elsewhere, "切断で利用者の切り替えを取り消した")

        // Chrome が前面にないとき、設定がないとき、登録がないとき、期限切れのときは、自動で開かない。
        for (label, setup) in [("Chrome が前面にない", { frontmost = false }), ("設定がない", { target = nil }),
                               ("登録がない", { fake.records[file.path] = nil }),
                               ("期限切れ", { fake.records[file.path] = EnrolledPassphrase(passphrase: Data(password.utf8), enteredAt: Date().addingTimeInterval(-15 * 24 * 60 * 60)) })] {
            frontmost = true
            target = file
            fake.records[file.path] = EnrolledPassphrase(passphrase: Data(password.utf8), enteredAt: Date())
            setup()
            let idle = VaultSession(biometrics: biometrics.gate, enrollments: fake.gate)
            let idleApproval = make(idle)
            let refused = FakeConnection()
            let attempts = fake.attempts.count
            idleApproval.receive(prepare, from: refused)
            require(refused.last == "locked" && fake.attempts.count == attempts && idle.url == nil, "\(label)ときに自動で開いた")
        }
    }
}

extension RoundTrip {
    /// 指紋が通ってから開き終えるまで「保管庫を開いています…」の画面を出し、どの終わり方でも閉じる。
    @MainActor
    static func checkBrowserOpening(at file: URL, password: String) async throws {
        try VaultFile.write(try VaultCodec.transform(2, browserFixture(), Data(password.utf8)), to: file, expected: nil)
        let prepare = Data(#"{"v":2,"op":"prepare","r":"0123456789abcdef-_RQ","origin":"https://login.example.com","fields":"both"}"#.utf8)
        enum End: CaseIterable { case opened, wrongPassphrase, touchIDCancelled, cancelled, disconnected, expired, linkOff, locked }
        for end in End.allCases {
            let fake = FakeEnrollments()
            fake.records[file.path] = EnrolledPassphrase(passphrase: Data((end == .wrongPassphrase ? "違うパスフレーズ" : password).utf8), enteredAt: Date())
            let session = VaultSession(biometrics: FakeBiometrics().gate, enrollments: fake.gate)
            var openings = 0, showing = false, asked = 0
            var cancel: @MainActor () -> Void = {}
            var timers: [@MainActor () -> Void] = []
            var clock = ContinuousClock.now
            let approval = BrowserApproval(session: session, present: { _, _ in
                require(!showing, "承認の画面を出す前に、開いている途中の画面を閉じる")
                asked += 1
                return {}
            }, presentOpening: { _, action in
                (openings, showing, cancel) = (openings + 1, true, action)
                return { showing = false }
            }, checkIdle: {}, autoOpenTarget: { file }, now: { clock }, after: { _, action in timers.append(action) })
            let connection = FakeConnection()
            approval.receive(prepare, from: connection)
            require(openings == 0, "指紋が通る前に、開いている途中の画面を出した")
            try await fake.answer(0, end == .touchIDCancelled ? .cancelled : .verified(()), completion: nil)
            if end != .touchIDCancelled {
                for _ in 0..<1000 where openings == 0 { try await Task.sleep(for: .milliseconds(5)) }
                require(openings == 1 && showing && asked == 0 && session.document == nil, "\(end)：復号のあいだに画面を出す")
            }
            switch end {
            case .opened, .wrongPassphrase, .touchIDCancelled: break
            case .cancelled: cancel()
            case .disconnected: approval.disconnected(connection)
            case .expired:
                clock = clock.advanced(by: BrowserApproval.askLimit)
                timers.forEach { $0() }
            case .linkOff: approval.cancelPending()
            case .locked: session.lock()
            }
            if [.cancelled, .disconnected, .expired, .linkOff].contains(end) { require(!showing, "\(end)：すぐに閉じる") }
            for _ in 0..<1000 where session.busy || session.verifyingBiometrics || (end != .disconnected && asked == 0 && connection.last == nil) {
                try await Task.sleep(for: .milliseconds(10))
            }
            require(!showing && openings == (end == .touchIDCancelled ? 0 : 1), "\(end)：画面が残った")
            require((session.document != nil) == (end == .opened) && asked == (end == .opened ? 1 : 0), "\(end)：開いたときだけ承認を求める")
            let expected: String? = end == .opened || end == .disconnected ? nil : end == .cancelled ? "cancelled" : "locked"
            require(connection.last == expected, "\(end)：応答")
            if end == .cancelled {
                let again = FakeConnection()
                approval.receive(prepare, from: again)
                require(again.last == "locked" && fake.attempts.count == 1, "取り消したあとに自動で開いた")
            }
        }
        print("保管庫を開いている途中の画面が、指紋が通ってから出て、どの終わり方でも閉じることを確認しました。")
    }
}

extension RoundTrip {
    /// 起動したときに既定の保管庫を選ぶ。ファイルがなければ選ばず、選んだあとも Chrome から呼ばれたら Touch ID で開ける。
    @MainActor static func checkDefaultVault(at file: URL, password: String) async throws {
        try VaultFile.write(try VaultCodec.transform(2, browserFixture(), Data(password.utf8)), to: file, expected: nil)
        let biometrics = FakeBiometrics()
        let fake = FakeEnrollments()
        fake.records[file.path] = EnrolledPassphrase(passphrase: Data(password.utf8), enteredAt: Date())
        let session = VaultSession(biometrics: biometrics.gate, enrollments: fake.gate)
        session.selectDefault(file.deletingLastPathComponent().appendingPathComponent("ない保管庫.age"))
        require(session.url == nil, "ファイルのない既定の保管庫は選ばない")
        session.selectDefault(file.deletingLastPathComponent())
        require(session.url == nil, "フォルダは既定の保管庫として選ばない")
        session.selectDefault(file)
        require(session.url == file && session.document == nil && fake.attempts.isEmpty, "既定の保管庫を選ぶだけで、開かない")
        let other = file.deletingLastPathComponent().appendingPathComponent("別の保管庫.age")
        try FileManager.default.copyItem(at: file, to: other)
        session.selectDefault(other)
        require(session.url == file, "選んだあとは既定の保管庫に替えない")
        guard let opening = session.openForBrowser(file) else { return require(false, "既定で選んだ保管庫を Chrome から呼ばれて開けない") }
        try await fake.answer(0, .verified(()), completion: nil)
        let opened = await opening.value
        require(opened && session.document != nil, "既定で選んだ保管庫を、Chrome から呼ばれたら Touch ID で開く")
        session.lock()
        require(session.openForBrowser(file) == nil, "手でロックしたあとは、Chrome から呼ばれても開かない")
        print("起動したときに既定の保管庫を選ぶことと、Chrome から呼ばれたときの開き方を確認しました。")
    }
}
