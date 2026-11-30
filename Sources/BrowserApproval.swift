import Foundation
import Combine

/// 本体からブラウザへの応答。失敗の符号は docs/browser-extension.md の「メッセージ」の表と同じ。
struct BrowserReply: Encodable, Equatable {
    var v = 1
    let status: String
    var r: String? = nil
    var username: String? = nil
    var password: String? = nil
}

/// ブラウザとの接続。ソケットや XPC の層が実装する。close したあとは、その接続のメッセージを渡さない。
@MainActor
protocol BrowserConnection: AnyObject {
    func send(_ reply: BrowserReply)
    func close()
}

/// 承認の画面に出す内容。候補が空なら、一致する項目がないことを示す。
struct ApprovalRequest {
    let origin: LoginOrigin
    let candidates: [LoginCandidate]
}

/// 承認の画面を出し、利用者が選んだ行（取り消しなら nil）で done を呼ぶ。戻り値は画面を閉じる関数で、閉じたあとの done は無視する。
typealias ApprovalPresenter = @MainActor (ApprovalRequest, @escaping @MainActor (Int?) -> Void) -> @MainActor () -> Void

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
        let generation: Int
        /// 候補の行と、その項目の UUID。take のときに、同じ行に同じ項目があることを確かめ直す。
        let rows: [Int: String]
        var deadline: ContinuousClock.Instant
        var dismiss: (@MainActor () -> Void)? = nil
        /// 承認された行。承認を待つあいだは nil。
        var row: Int? = nil
    }

    private struct Message: Decodable {
        let v: Int
        let op: String
        let r: String
        let origin: String?
    }

    private var hold: Hold?
    private var issued: UInt64 = 0
    private let session: VaultSession
    private let present: ApprovalPresenter
    private let checkIdle: @MainActor () -> Void
    private let now: () -> ContinuousClock.Instant
    private let after: (ContinuousClock.Instant, @escaping @MainActor () -> Void) -> Void
    private var watch: AnyCancellable?

    /// checkIdle は自動ロックの期限をその場で判定し、過ぎていればロックする。ブラウザからの着信は利用者の操作に数えない。
    /// 期限の判定（now）と期限のタイマー（after）は同じ時計の絶対時刻を使う。システムの時刻を変えても戻らない。
    init(session: VaultSession, present: @escaping ApprovalPresenter, checkIdle: @escaping @MainActor () -> Void,
         now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now },
         after: @escaping (ContinuousClock.Instant, @escaping @MainActor () -> Void) -> Void = { deadline, action in
             Task { @MainActor in
                 try? await Task.sleep(until: deadline, clock: .continuous)
                 action()
             }
         }) {
        self.session = session
        self.present = present
        self.checkIdle = checkIdle
        self.now = now
        self.after = after
        // 保管庫を開く、別名で保存する、項目を変える、画面を隠す、ロックすると世代が変わり、承認を失効させる。
        watch = session.$vaultGeneration.dropFirst().sink { [weak self] _ in self?.revoke() }
    }

    /// 接続から届いた一件のメッセージ（長さを除いた JSON）を処理する。
    func receive(_ data: Data, from connection: BrowserConnection) {
        switch Self.parse(data) {
        case let message? where message.op == "prepare": prepare(message.r, message.origin ?? "", from: connection)
        case let message? where message.op == "take": take(message.r, from: connection)
        default: reject(connection)
        }
    }

    /// 接続が切れたとき。その接続の承認を、応答せずに捨てる。
    func disconnected(_ connection: BrowserConnection) {
        guard let current = hold, current.connection === connection else { return }
        hold = nil
        current.dismiss?()
    }

    /// 連携を切ったときなど、待っている承認と承認済みの要求を失効させる。
    func revoke() {
        guard let current = hold else { return }
        hold = nil
        current.dismiss?()
        finish(current.connection, current.row == nil ? "cancelled" : "stale", current.r)
    }

    private func prepare(_ r: String, _ requested: String, from connection: BrowserConnection) {
        if let current = hold, current.connection === connection { return reject(connection) }  // 同じ接続での二度目の prepare
        guard let origin = LoginOrigin(request: requested) else { return reject(connection) }
        // 期限は受け付けた時点から数え、候補を探す時間で、一致する項目の有無が応答時間に表れないようにする。
        let deadline = now().advanced(by: Self.askLimit)
        checkIdle()
        switch session.readiness {
        case .busy: return finish(connection, "busy", r)
        case .locked: return finish(connection, "locked", r)
        case .ready: break
        }
        guard hold == nil, let document = session.document else { return finish(connection, "busy", r) }
        // 一致する項目がなくても枠を取って画面を出し、利用者が閉じるか期限が来るまで応答しない。
        let candidates = document.loginCandidates(for: origin)
        issued &+= 1
        let id = issued
        hold = Hold(id: id, connection: connection, r: r, generation: session.vaultGeneration,
                    rows: Dictionary(uniqueKeysWithValues: candidates.map { ($0.row, $0.uuid) }), deadline: deadline)
        after(deadline) { [weak self] in self?.expire(id) }
        let dismiss = present(ApprovalRequest(origin: origin, candidates: candidates)) { [weak self] row in self?.answer(id, row) }
        if hold?.id == id, hold?.row == nil { hold?.dismiss = dismiss } else if hold?.id != id { dismiss() }
    }

    private func answer(_ id: UInt64, _ row: Int?) {
        guard var current = hold, current.id == id, current.row == nil else { return }  // 失効したあとの操作
        // 期限のタイマーより先に、期限を過ぎた承認の操作が届くことがある。
        guard now() < current.deadline else { return revoke() }
        guard let row, current.rows[row] != nil else {
            hold = nil
            return finish(current.connection, "cancelled", current.r)
        }
        current.row = row
        current.dismiss = nil
        current.deadline = now().advanced(by: Self.takeLimit)
        hold = current
        after(current.deadline) { [weak self] in self?.expire(id) }
        current.connection.send(BrowserReply(status: "approved", r: current.r))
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
        connection.send(BrowserReply(status: "fill", r: r, username: login.username, password: login.password))
        connection.close()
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
    private static func parse(_ data: Data) -> Message? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = try? JSONDecoder().decode(Message.self, from: data), message.v == 1,
              (16...64).contains(message.r.utf8.count),
              message.r.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_") })
        else { return nil }
        switch (message.op, Set(object.keys), message.origin) {
        case ("prepare", ["v", "op", "r", "origin"], _?), ("take", ["v", "op", "r"], nil): return message
        default: return nil
        }
    }
}
