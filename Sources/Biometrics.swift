import Foundation
import LocalAuthentication

/// 指紋の照合1回の結果。Value は照合で得るもの（画面を戻すだけなら Void、保管庫を開くならパスフレーズ）。
enum BiometricOutcome<Value: Sendable>: Sendable {
    case verified(Value)
    /// 利用者が取り消した、またはロックや画面ロックで中断された。知らせる必要はない。
    case cancelled
    /// 照合に失敗した。指紋が合わない、ロックアウトされた、指紋が登録されていないなど。
    case failed(String)
}

/// 指紋の照合。指紋だけを認め、Mac のログインパスワードでの代替は認めない。
/// 試験では available と begin を差し替える。
struct Biometrics: Sendable {

    /// この Mac で指紋の照合を使えるかどうか。ボタンを出すかどうかに使う。
    let available: @MainActor @Sendable () -> Bool
    /// 照合を1回始める。reason は、システムのダイアログの「Kagitaba で次の操作を実行しようとしています:」に続く文。
    let begin: @MainActor @Sendable (_ reason: String) -> BiometricAttempt<Void>

    static let touchID = Biometrics(
        available: { TouchID.problem(LAContext()) == nil },
        begin: { reason in
            TouchID.attempt { context in
                try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
                    ? .verified(()) : .failed(TouchID.retry)
            }
        })
}

/// 始めた照合1回分。Session が持ち、取り消すときはこの試行だけを取り消す。
@MainActor
final class BiometricAttempt<Value: Sendable> {
    let result: Task<BiometricOutcome<Value>, Never>
    private let cancelAction: @MainActor () -> Void

    init(result: Task<BiometricOutcome<Value>, Never>, cancel: @escaping @MainActor () -> Void) {
        self.result = result
        cancelAction = cancel
    }

    func cancel() { cancelAction() }
}

enum TouchID {
    static let retry = "Touch ID で確認できませんでした。もう一度試すか、保管庫のパスフレーズを入力してください。"
    static let unavailable = "Touch ID を使えません。保管庫のパスフレーズを入力してください。"
    static let lockout = "Touch ID がロックされています。保管庫のパスフレーズを入力してください。"

    /// 指紋だけの照合を Touch ID でできなければ、その理由を返す。
    static func problem(_ context: LAContext) -> String? {
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error), context.biometryType == .touchID { return nil }
        return error?.code == LAError.biometryLockout.rawValue ? lockout : unavailable
    }

    /// 照合を1回始める。照合の結果を使い回さないよう、試行ごとに新しい LAContext を使い、取り消しはこの試行の LAContext だけに効かせる。
    /// work は指紋の照合を伴う処理で、LAError は取り消し・ロックアウトなどに読み替える。それ以外のエラーは other で読み替える。
    @MainActor
    static func attempt<Value: Sendable>(other: @escaping @Sendable (Error) -> BiometricOutcome<Value> = { _ in .failed(retry) },
                                         _ work: @escaping @Sendable (LAContext) async throws -> BiometricOutcome<Value>) -> BiometricAttempt<Value> {
        let context = LAContext()
        context.localizedFallbackTitle = ""                    // 「パスワードを入力」の代替を出さない
        context.touchIDAuthenticationAllowableReuseDuration = 0  // Mac のロック解除に使った指紋を流用しない
        if let problem = problem(context) {
            return BiometricAttempt(result: Task { .failed(problem) }, cancel: {})
        }
        let box = ContextBox(context)
        // 指紋を待つあいだ処理を止めるもの（Secure Enclave の鍵交換）があるので、メインスレッドの外で動かす。
        return BiometricAttempt(result: Task.detached {
            do {
                return try await work(box.context)
            } catch let error as LAError {
                switch error.code {
                case .userCancel, .systemCancel, .appCancel, .userFallback: return .cancelled
                case .biometryLockout: return .failed(lockout)
                case .biometryNotEnrolled, .biometryNotAvailable: return .failed(unavailable)
                default: return other(error)
                }
            } catch {
                return other(error)
            }
        }, cancel: { box.context.invalidate() })
    }
}

/// LAContext を照合の Task に渡すための入れ物。LAContext の評価と invalidate はどのスレッドからでも呼べる。
private final class ContextBox: @unchecked Sendable {
    let context: LAContext
    init(_ context: LAContext) { self.context = context }
}
