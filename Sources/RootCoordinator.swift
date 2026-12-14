import UIKit

/// 启动编排：验证门 → 主程序；心跳失败踢回验证门
final class RootCoordinator {

    private let window: UIWindow
    private var heartbeatTimer: Timer?
    private var gate: GateViewController?
    private weak var main: WebViewController?

    init(window: UIWindow) {
        self.window = window
    }

    func start() {
        showGate(auto: true)
    }

    // MARK: - 验证门

    private func showGate(auto: Bool) {
        stopHeartbeat()
        let g = GateViewController()
        g.onSuccess = { [weak self] in
            self?.showMain()
        }
        gate = g
        UIView.transition(with: window, duration: 0.25, options: .transitionCrossDissolve) {
            self.window.rootViewController = g
        }
    }

    // MARK: - 主程序

    private func showMain() {
        let vc = WebViewController()
        vc.onSessionExpired = { [weak self] in
            KMStore.clear()
            XbzhanAPI.shared.resetToken()
            self?.showGate(auto: false)
        }
        main = vc
        UIView.transition(with: window, duration: 0.3, options: .transitionCrossDissolve) {
            self.window.rootViewController = vc
        }
        startHeartbeat()
    }

    // MARK: - 心跳

    private func startHeartbeat() {
        stopHeartbeat()
        let account = KMStore.account
        guard !account.isEmpty else { return }
        let interval = max(60, XbzhanAPI.softJump)
        let t = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.beat()
        }
        RunLoop.main.add(t, forMode: .common)
        heartbeatTimer = t
        // 首次轻量心跳，确认在线
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.beat() }
    }

    private func stopHeartbeat() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
    }

    private func beat() {
        let account = KMStore.account
        guard !account.isEmpty else { return }
        XbzhanAPI.shared.heartbeat(account: account) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let r) where r.isOK:
                break
            case .success(let r):
                if AppConfig.killOnHeartbeatFail {
                    DispatchQueue.main.async {
                        let msg = r.msg.isEmpty ? "该卡密已在其他设备登录或已到期" : r.msg
                        self.main?.onSessionExpired?()
                        self.alert("下线通知", msg)
                    }
                }
            case .failure:
                break
            }
        }
    }

    private func alert(_ title: String, _ message: String) {
        let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "重新登录", style: .default))
        window.rootViewController?.present(a, animated: true)
    }
}
