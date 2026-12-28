import AppKit
import Combine

/// 本体からブラウザへの応答。失敗の符号は docs/browser-extension.md の「メッセージ」の表と同じ。
struct BrowserReply: Codable, Equatable {
    var v = 2
    let status: String
    var r: String? = nil
    var username: String? = nil
    var password: String? = nil
}

/// ブラウザとの接続。ソケットや XPC の層が実装する。close したあとは、その接続のメッセージを渡さない。
@MainActor
protocol BrowserConnection: AnyObject {
    /// 返事を書き出す。書き出せたら true。
    @discardableResult func send(_ reply: BrowserReply) -> Bool
    func close()
}

/// 入力する欄。ユーザー名とパスワードを別の画面で尋ねるフォームでは、片方だけを入力する。
enum LoginFields: String {
    case both, username, password
    var includesUsername: Bool { self != .password }
    var includesPassword: Bool { self != .username }
}

/// 承認の画面に出す内容。候補が空なら、一致する項目がないことを示す。
struct ApprovalRequest {
    let origin: LoginOrigin
    let candidates: [LoginCandidate]
    let canModify: Bool
    var fields = LoginFields.both
    /// 最初から選んでおく候補の行（前回このオリジンで入力した項目）。
    var preselected: Int? = nil
    /// 一致する項目がないとき、このオリジンを加える先として選べる項目を読む。利用者が「既存の項目に加える…」を押したときに呼ぶ
    /// （要求を受けた時点で全項目を読むと、一致する項目の有無が応答時間に表れるため）。
    var loadAddable: @MainActor () -> [LoginCandidate] = { [] }
    /// 一致する項目がないとき、移行元のデータのウェブサイトがこのオリジンに一致する項目の行。加える先として勧める。
    var suggested: [Int] = []
    /// 画面を閉じたときに前面を返すアプリ。保管庫を自動で開く前に前面だった Chrome。ふだんは nil（画面を出したときに前面だったアプリに返す）。
    var returnTo: NSRunningApplication? = nil
}

/// 承認の画面での利用者の操作。
enum ApprovalAnswer: Equatable {
    case cancel
    case approve(row: Int)
    /// 一致しなかったオリジンを、この行（UUID がそろうもの）の項目のログイン先に加える。今回の要求は取り消しになる。
    case addOrigin(row: Int, uuid: String)
    /// このオリジンをウェブサイトにした新しいログイン項目の下書きを、Kagitaba で開く。今回の要求は取り消しになる。
    case createItem
}

/// 承認の画面を出し、利用者の操作で done を呼ぶ。done は操作を受け付けたかを返す（オリジンを加えたかを画面に示すため）。
/// 戻り値は画面を閉じる関数で、閉じたあとの done は無視する。
typealias ApprovalPresenter = @MainActor (ApprovalRequest, @escaping @MainActor (ApprovalAnswer) -> Bool) -> @MainActor () -> Void

/// 指紋が通ってから復号を終えるまで、保管庫を開いていることを示す画面を出す。利用者が取り消したら cancel を呼ぶ。
/// returnTo は、利用者が閉じたときに前面を返すアプリ。戻り値は画面を閉じる関数。
typealias OpeningPresenter = @MainActor (_ returnTo: NSRunningApplication?, _ cancel: @escaping @MainActor () -> Void) -> @MainActor () -> Void

/// ブラウザへの入力の承認。承認の枠は本体全体で一件に限り、prepare を受け付けたときに取り、
/// take で承認を消したとき、取り消し、失効のどれかで放す。
@MainActor
final class BrowserApproval {
    static let askLimit = Duration.seconds(120)
    static let takeLimit = Duration.seconds(10)

    private struct Hold {
        let id: UInt64
        let connection: BrowserConnection
        let r: String
        let origin: LoginOrigin
        let fields: LoginFields
        let generation: Int
        /// 候補の行と、その項目の UUID。take のときに、同じ行に同じ項目があることを確かめ直す。
        let rows: [Int: String]
        var deadline: ContinuousClock.Instant
        /// オリジンを既存の項目に加えられるか（一致する項目がないか、確かめていない項目を勧めたとき）。
        var addable = false
        /// 一致する項目があるときに加えられる、勧めた項目の行。nil なら加える先にできる項目のどれにでも加えられる。
        var addOnly: Set<Int>? = nil
        var dismiss: (@MainActor () -> Void)? = nil
        /// 承認された行。承認を待つあいだは nil。
        var row: Int? = nil
    }

    private struct Message: Decodable {
        let v: Int
        let op: String
        let r: String
        let origin: String?
        let fields: String?
    }

    private var hold: Hold?
    /// 本体の起動直後に、既定の保管庫を Touch ID で開いているあいだ保留している要求。開けたら通常どおり承認を求める。
    private struct Pending {
        let id: UInt64
        let connection: BrowserConnection
        let r: String
        let origin: LoginOrigin
        let fields: LoginFields
        let deadline: ContinuousClock.Instant
        /// 開き始めたときの、本体のロックの回数。これが変わっていれば（利用者がロックや保管庫の切り替えをした）、取り消しでロックしない。
        let lockRequests: Int
        /// 開き始める前に前面だったアプリ（要求を送った Chrome）。承認の画面を閉じたら前面を返す。
        let returnTo: NSRunningApplication?
        /// 「保管庫を開いています…」の画面を閉じる関数。復号を始めるまでは nil。
        var dismiss: (@MainActor () -> Void)? = nil
    }
    private var pending: Pending?
    /// オリジンごとに、前回 take で返した項目の行と UUID。承認の画面で最初から選んでおくためだけに使う。
    private var remembered: [String: (row: Int, uuid: String)] = [:]
    /// オリジンを加えたあとも結果を示している画面を閉じる関数。ロックや連携を切ったときに閉じる。
    private var lingering: (@MainActor () -> Void)?
    private var issued: UInt64 = 0
    private let session: VaultSession
    private let present: ApprovalPresenter
    private let presentOpening: OpeningPresenter
    private let checkIdle: @MainActor () -> Void
    /// Kagitaba を前に出し、メインのウインドウを前面にする。新しい項目の下書きを開いたときに呼ぶ。
    private let bringForward: @MainActor () -> Void
    /// Chrome の要求で自動で開く保管庫（利用者が設定したもの）。設定がなければ nil。
    private let autoOpenTarget: @MainActor () -> URL?
    /// 最前面のアプリが Chrome ならそのアプリ、でなければ nil。身に覚えのない Touch ID の要求を減らすため、自動で開く前に確かめ、
    /// 承認の画面を閉じたら、このとき前面だった Chrome に前面を返す。
    private let frontmostBrowser: @MainActor () -> NSRunningApplication?
    private let now: () -> ContinuousClock.Instant
    private let after: (ContinuousClock.Instant, @escaping @MainActor () -> Void) -> Void
    private var watch: AnyCancellable?

    /// checkIdle は自動ロックの期限をその場で判定し、過ぎていればロックする。ブラウザからの着信は利用者の操作に数えない。
    /// 期限の判定（now）と期限のタイマー（after）は同じ時計の絶対時刻を使う。システムの時刻を変えても戻らない。
    init(session: VaultSession, present: @escaping ApprovalPresenter,
         presentOpening: @escaping OpeningPresenter = { _, _ in {} }, checkIdle: @escaping @MainActor () -> Void,
         bringForward: @escaping @MainActor () -> Void = {},
         autoOpenTarget: @escaping @MainActor () -> URL? = { nil },
         frontmostBrowser: @escaping @MainActor () -> NSRunningApplication? = { NSRunningApplication.current },
         now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now },
         after: @escaping (ContinuousClock.Instant, @escaping @MainActor () -> Void) -> Void = { deadline, action in
             Task { @MainActor in
                 try? await Task.sleep(until: deadline, clock: .continuous)
                 action()
             }
         }) {
        self.session = session
        self.bringForward = bringForward
        self.autoOpenTarget = autoOpenTarget
        self.frontmostBrowser = frontmostBrowser
        self.present = present
        self.presentOpening = presentOpening
        self.checkIdle = checkIdle
        self.now = now
        self.after = after
        // 保管庫を開く、別名で保存する、項目を変える、画面を隠す、ロックすると世代が変わり、承認を失効させる。
        // 前回選んだ項目も、世代が変わったら忘れる。
        watch = session.$vaultGeneration.dropFirst().sink { [weak self] _ in self?.reset() }
    }

    /// 接続から届いた一件のメッセージ（長さを除いた JSON）を処理する。
    func receive(_ data: Data, from connection: BrowserConnection) {
        switch Self.parse(data) {
        case let message? where message.op == "prepare":
            prepare(message.r, message.origin ?? "", LoginFields(rawValue: message.fields ?? "") ?? .both, from: connection)
        case let message? where message.op == "take": take(message.r, from: connection)
        default: reject(connection)
        }
    }

    /// 接続が切れたとき。その接続の承認を、応答せずに捨てる。
    func disconnected(_ connection: BrowserConnection) {
        if let waiting = pending, waiting.connection === connection {
            // 保管庫を開いている途中で接続が切れたら、その照合と復号を取り消す（遅れて成功しても開かない）。
            endPending()
            abandon(waiting)
            return
        }
        guard let current = hold, current.connection === connection else { return }
        hold = nil
        current.dismiss?()
    }

    /// 連携を切ったときと世代が変わったとき。承認を失効させ、前回選んだ項目も忘れる。
    func reset() {
        remembered.removeAll()
        lingering?()
        lingering = nil
        revoke()
    }

    /// 連携を切ったとき。保管庫を自動で開いている途中なら取り消す（世代の変化では取り消さない。開けたときにも世代は変わる）。
    func cancelPending() {
        guard let waiting = pending else { return }
        endPending()
        abandon(waiting)
        finish(waiting.connection, "locked", waiting.r)
    }

    /// 保留を終え、「保管庫を開いています…」の画面を出していれば閉じる。
    private func endPending() {
        let dismiss = pending?.dismiss
        pending = nil
        dismiss?()
    }

    /// 指紋が通って復号を始めたとき。承認の画面が出るまで、開いていることを示す。
    private func showOpening(_ id: UInt64) {
        guard let waiting = pending, waiting.id == id else { return }
        pending?.dismiss = presentOpening(waiting.returnTo) { [weak self] in self?.cancelOpening(id) }
    }

    /// 利用者が「保管庫を開いています…」の画面で取り消したとき。Touch ID を取り消したときと同じく、保管庫を開かず、次の要求でも自動で開かない。
    private func cancelOpening(_ id: UInt64) {
        guard let waiting = pending, waiting.id == id else { return }
        endPending()
        abandon(waiting)
        session.declineBrowserOpen()
        finish(waiting.connection, "cancelled", waiting.r)
    }

    /// 自動で開いている途中の照合と復号を取り消す。開いてしまっていれば閉じる。
    /// 開き始めたあとに利用者がロックや保管庫の切り替えをしていれば、利用者の操作を取り消さないよう、何もしない。
    private func abandon(_ waiting: Pending) {
        guard session.lockRequests == waiting.lockRequests else { return }
        session.abandonBrowserOpen()
    }

    /// 待っている承認と承認済みの要求を失効させる。
    func revoke() {
        guard let current = hold else { return }
        hold = nil
        current.dismiss?()
        finish(current.connection, current.row == nil ? "cancelled" : "stale", current.r)
    }

    private func prepare(_ r: String, _ requested: String, _ fields: LoginFields, from connection: BrowserConnection) {
        if let current = hold, current.connection === connection { return reject(connection) }  // 同じ接続での二度目の prepare
        if let waiting = pending, waiting.connection === connection { return reject(connection) }
        guard let origin = LoginOrigin(request: requested) else { return reject(connection) }
        // 期限は受け付けた時点から数え、候補を探す時間で、一致する項目の有無が応答時間に表れないようにする。
        // 保管庫を自動で開くときも、開くまでの時間を含めて同じ期限にする。
        let deadline = now().advanced(by: Self.askLimit)
        checkIdle()
        if pending != nil { return finish(connection, "busy", r) }
        let id = issued &+ 1
        if session.readiness == .locked, hold == nil, let browser = frontmostBrowser(), let target = autoOpenTarget(),
           let opening = session.openForBrowser(target, decrypting: { [weak self] in self?.showOpening(id) }) {
            issued = id
            pending = Pending(id: id, connection: connection, r: r, origin: origin, fields: fields, deadline: deadline,
                              lockRequests: session.lockRequests, returnTo: browser)
            after(deadline) { [weak self] in self?.expirePending(id) }
            Task { [weak self] in
                let opened = await opening.value
                self?.resumePending(id, opened: opened)
            }
            return
        }
        ask(r, origin, fields, from: connection, deadline: deadline)
    }

    /// 保管庫を開き終えたら、保留した要求を通常どおり処理する。開けなかったら locked を返す。
    private func resumePending(_ id: UInt64, opened: Bool) {
        guard let waiting = pending, waiting.id == id else { return }
        endPending()
        // 照合のあいだに利用者がロックや保管庫の切り替えをしていれば、この要求では承認を求めない（利用者の操作はそのまま）。
        guard opened, now() < waiting.deadline, session.lockRequests == waiting.lockRequests else {
            // 期限を過ぎてから開けたときは、期限のタイマーと同じく閉じる。開けなかったときは、次の要求では自動で開かない。
            if opened { abandon(waiting) } else if session.lockRequests == waiting.lockRequests { session.declineBrowserOpen() }
            return finish(waiting.connection, "locked", waiting.r)
        }
        ask(waiting.r, waiting.origin, waiting.fields, from: waiting.connection, deadline: waiting.deadline, returnTo: waiting.returnTo)
    }

    /// 保管庫を開き終える前に期限が来たら、照合と復号を取り消して locked を返す。
    private func expirePending(_ id: UInt64) {
        guard let waiting = pending, waiting.id == id, now() >= waiting.deadline else { return }
        endPending()
        abandon(waiting)
        finish(waiting.connection, "locked", waiting.r)
    }

    /// 承認を求める。本体が秘密を渡せる状態でなければ、その状態を返す。
    private func ask(_ r: String, _ origin: LoginOrigin, _ fields: LoginFields, from connection: BrowserConnection,
                     deadline: ContinuousClock.Instant, returnTo: NSRunningApplication? = nil) {
        switch session.readiness {
        case .busy: return finish(connection, "busy", r)
        case .locked: return finish(connection, "locked", r)
        case .ready: break
        }
        guard hold == nil, let document = session.document else { return finish(connection, "busy", r) }
        // 一致する項目がなくても枠を取って画面を出し、利用者が閉じるか期限が来るまで応答しない。
        let candidates = document.loginCandidates(for: origin)
        let canModify = session.canModifyFromBrowser
        // 一致する項目の有無にかかわらず探す（有無が応答時間に表れないように）。
        let suggestedItems = canModify ? document.unverifiedMatches(for: origin) : []
        let suggested = suggestedItems.map(\.row)
        let last = remembered[origin.text]
        let preselected = candidates.first { $0.row == last?.row && $0.uuid == last?.uuid }?.row
        issued &+= 1
        let id = issued
        hold = Hold(id: id, connection: connection, r: r, origin: origin, fields: fields, generation: session.vaultGeneration,
                    rows: Dictionary(uniqueKeysWithValues: candidates.map { ($0.row, $0.uuid) }), deadline: deadline,
                    addable: canModify && (candidates.isEmpty || !suggested.isEmpty), addOnly: candidates.isEmpty ? nil : Set(suggested))
        after(deadline) { [weak self] in self?.expire(id) }
        var request = ApprovalRequest(origin: origin, candidates: candidates, canModify: canModify, fields: fields, preselected: preselected)
        request.suggested = suggested
        request.returnTo = returnTo
        if hold?.addable == true {
            request.loadAddable = { [weak self] in
                guard let self, self.session.canModifyFromBrowser, let current = self.hold, current.id == id,
                      self.session.vaultGeneration == current.generation else { return [] }
                // 一致する項目があるときは、勧めた項目だけ（要求を受けたときに読んだもの）。保管庫の世代が同じなので、そのまま使える。
                return current.addOnly == nil ? self.session.document?.loginItemsForAdding() ?? [] : suggestedItems
            }
        }
        let dismiss = present(request) { [weak self] answer in self?.answer(id, answer) ?? false }
        if hold?.id == id, hold?.row == nil { hold?.dismiss = dismiss } else if hold?.id != id { dismiss() }
    }

    private func answer(_ id: UInt64, _ answer: ApprovalAnswer) -> Bool {
        guard var current = hold, current.id == id, current.row == nil else { return false }  // 失効したあとの操作
        // 期限のタイマーより先に、期限を過ぎた承認の操作が届くことがある。
        guard now() < current.deadline else { revoke(); return false }
        let row: Int
        switch answer {
        case .approve(let chosen) where current.rows[chosen] != nil:
            row = chosen
        case .addOrigin(let target, let uuid) where session.canModifyFromBrowser && current.addable && current.addOnly?.contains(target) != false:
            return addOrigin(current, target, uuid)
        case .createItem where session.canModifyFromBrowser:
            return createItem(current)
        case .addOrigin, .createItem:
            // 閲覧のみの場合や、追加先を選べない場合は、要求を取り消して変更を拒む。
            hold = nil
            finish(current.connection, "cancelled", current.r)
            return false
        default:
            hold = nil
            finish(current.connection, "cancelled", current.r)
            return true
        }
        current.row = row
        current.dismiss = nil
        current.deadline = now().advanced(by: Self.takeLimit)
        hold = current
        after(current.deadline) { [weak self] in self?.expire(id) }
        current.connection.send(BrowserReply(status: "approved", r: current.r))
        return true
    }

    /// 一致しなかったオリジンを項目のログイン先に加える。今回の要求は、加える前に取り消して接続を閉じる。
    /// 秘密は、利用者がもう一度呼び出して承認したときに初めて渡す。
    /// 追加先は、いまの保管庫で加える先として選べる項目（行と UUID がそろうもの）に限る。
    private func addOrigin(_ current: Hold, _ row: Int, _ uuid: String) -> Bool {
        hold = nil
        finish(current.connection, "cancelled", current.r)
        checkIdle()
        let added = session.canModifyFromBrowser && session.vaultGeneration == current.generation &&
            session.document?.loginItemsForAdding().contains(where: { $0.row == row && $0.uuid == uuid }) == true &&
            session.addLoginOrigin(current.origin, row: row, uuid: uuid)
        // 結果の画面は、ロックや連携を切ったときに閉じる。加えると世代が変わり reset が呼ばれるので、そのあとで控える。
        // 前の結果の画面が残っていれば閉じる。
        lingering?()
        lingering = current.dismiss
        return added
    }

    /// このオリジンをウェブサイトにした新しいログイン項目の下書きを開く。今回の要求は、開く前に取り消して接続を閉じる。
    /// 秘密は、利用者が下書きを適用し、もう一度呼び出して承認したときに初めて渡す（保存は、項目を残すためのもの）。
    /// 下書きを開けたかどうかを返す。開けたら Kagitaba を前に出す。
    private func createItem(_ current: Hold) -> Bool {
        hold = nil
        finish(current.connection, "cancelled", current.r)
        // 自動ロックの判定でロックしても今回の画面が残らないよう、判定の前に控える。前の結果の画面は閉じる。
        lingering?()
        lingering = current.dismiss
        checkIdle()
        guard session.canModifyFromBrowser, session.vaultGeneration == current.generation, session.startNewLogin(for: current.origin) else { return false }
        // 開けたら画面は閉じるので、控えを手放す（閉じられなかった画面だけを、ロックなどで閉じる）。
        lingering = nil
        bringForward()
        return true
    }

    private func expire(_ id: UInt64) {
        guard let current = hold, current.id == id, now() >= current.deadline else { return }
        revoke()
    }

    /// 照合、期限・世代・本体の状態の確認、承認を消すこと、返す値を決めることを一つの同期処理で行い、送信だけをそのあとに置く。
    private func take(_ r: String, from connection: BrowserConnection) {
        guard let current = hold, current.connection === connection else { return reject(connection) }
        // 承認を先に消す。照合に失敗しても、確認の途中でロックしても、この承認は使えない。
        hold = nil
        current.dismiss?()
        guard current.r == r, let row = current.row else { return reject(connection) }
        guard now() < current.deadline else { return finish(connection, "stale", r) }
        checkIdle()
        switch session.readiness {
        case .busy: return finish(connection, "busy", r)
        case .locked: return finish(connection, "locked", r)
        case .ready: break
        }
        guard session.vaultGeneration == current.generation, let document = session.document,
              document.entries.first(where: { $0.id == row })?.uuid == current.rows[row], let login = document.loginCredentials(row) else {
            return finish(connection, "stale", r)
        }
        // 次の承認の画面で、この項目を最初から選んでおく。
        remembered[current.origin.text] = (row, current.rows[row] ?? "")
        // 承認した欄の値だけを返す。ユーザー名だけの画面では、パスワードを本体の外に出さない。
        let sent = connection.send(BrowserReply(status: "fill", r: r, username: current.fields.includesUsername ? login.username : nil,
                                                password: current.fields.includesPassword ? login.password : nil))
        connection.close()
        // 値を拡張機能に渡せたときだけ、この Mac の参照履歴に記録する。
        if sent { session.noteReference(row) }
    }

    private func finish(_ connection: BrowserConnection, _ status: String, _ r: String) {
        connection.send(BrowserReply(status: status, r: r))
        connection.close()
    }

    /// 順序に合わないメッセージや形の不正なメッセージ。保留せずに接続を閉じる。
    private func reject(_ connection: BrowserConnection) {
        disconnected(connection)
        connection.send(BrowserReply(status: "bad_request"))
        connection.close()
    }

    /// 形の正しいメッセージだけを返す。キーの顔ぶれは op ごとに決まっていて、r は操作ごとの乱数（英数字、- と _ で16〜64文字）。
    /// prepare の fields は both、username、password のどれか。
    private static func parse(_ data: Data) -> Message? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = try? JSONDecoder().decode(Message.self, from: data), message.v == 2,
              (16...64).contains(message.r.utf8.count),
              message.r.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_") })
        else { return nil }
        switch (message.op, Set(object.keys), message.origin, message.fields.flatMap(LoginFields.init(rawValue:))) {
        case ("prepare", ["v", "op", "r", "origin", "fields"], _?, _?), ("take", ["v", "op", "r"], nil, nil): return message
        default: return nil
        }
    }
}
