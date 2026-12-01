import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// 指紋の照合1回の結果。Value は照合で得るもの（画面を戻すだけなら Void、保管庫を開くならパスフレーズ）。
enum BiometricOutcome<Value: Sendable>: Sendable {
    case verified(Value)
    /// 利用者が取り消した、またはロックや画面ロックで中断された。知らせる必要はない。
    case cancelled
    /// 照合に失敗した。指紋が合わない、ロックアウトされた、指紋が登録されていないなど。
    case failed(String)
}

/// 指紋の照合。指紋だけを認め、Mac のログインパスワードでの代替は認めない。
/// 照合には、その時点で登録されている指紋に結び付けた Secure Enclave の鍵を使う。あとから指紋を足すと鍵が使えなくなり、照合は通らない。
/// 試験では available、makeKey、begin を差し替える。
struct Biometrics: Sendable {

    /// この Mac で指紋の照合を使えるかどうか。ボタンを出すかどうかに使う。
    let available: @MainActor @Sendable () -> Bool
    /// 今登録されている指紋に結び付けた鍵を作り、その参照（この Mac の Secure Enclave でしか使えない）を返す。
    /// 作るときに指紋は求められない。作れなければ nil。
    let makeKey: @MainActor @Sendable () -> Data?
    /// key を使って照合を1回始める。reason は、システムのダイアログの「Kagitaba で次の操作を実行しようとしています:」に続く文。
    let begin: @MainActor @Sendable (_ reason: String, _ key: Data) -> BiometricAttempt<Void>

    static let touchID = Biometrics(
        available: { TouchID.problem(LAContext()) == nil },
        makeKey: { try? TouchID.makeKey().dataRepresentation },
        begin: { reason, key in
            // 鍵が使えないとき（作ったあとに指紋の登録が変わったなど）は、照合が通らなかったものとして扱う。
            TouchID.attempt(other: { _ in .failed(TouchID.keyUnusable) }) { context in
                context.localizedReason = reason
                let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: key, authenticationContext: context)
                _ = try key.sharedSecretFromKeyAgreement(with: key.publicKey)
                return .verified(())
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
    static let keyUnusable = "Touch ID で確認できませんでした。保管庫を開いたあとに、この Mac の指紋の登録が変わった可能性があります。保管庫のパスフレーズを入力してください。"

    /// 今登録されている指紋だけで使える Secure Enclave の鍵を作る。指紋を足したり消したりすると使えなくなる。
    static func makeKey() throws -> SecureEnclave.P256.KeyAgreement.PrivateKey {
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                           [.privateKeyUsage, .biometryCurrentSet], &error) else {
            throw error!.takeRetainedValue() as Error
        }
        return try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
    }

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
                case .authenticationFailed: return .failed(retry)
                case .biometryLockout: return .failed(lockout)
                case .biometryNotEnrolled, .biometryNotAvailable: return .failed(unavailable)
                default: return other(error)
                }
            } catch {
                return isCancellation(error) ? .cancelled : other(error)
            }
        }, cancel: { box.context.invalidate() })
    }

    /// Secure Enclave の鍵の操作で、指紋のダイアログを取り消したときのエラーか。LAError のほか、
    /// CryptoTokenKit やキーチェーンの取り消しとして届くことがある（元のエラーに包まれていることもある）。
    static func isCancellation(_ error: Error) -> Bool {
        let ns = error as NSError
        let cancelled = (ns.domain == LAErrorDomain && [LAError.userCancel, .systemCancel, .appCancel, .userFallback].map(\.rawValue).contains(ns.code)) ||
            (ns.domain == "CryptoTokenKit" && ns.code == -4) ||   // TKError.Code.canceledByUser
            (ns.domain == NSOSStatusErrorDomain && ns.code == Int(errSecUserCanceled))
        if cancelled { return true }
        guard let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error else { return false }
        return isCancellation(underlying)
    }
}

/// LAContext を照合の Task に渡すための入れ物。LAContext の評価と invalidate はどのスレッドからでも呼べる。
private final class ContextBox: @unchecked Sendable {
    let context: LAContext
    init(_ context: LAContext) { self.context = context }
}
