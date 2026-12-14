import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {

    var window: UIWindow?
    private var coordinator: RootCoordinator?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.backgroundColor = UIColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1)

        // 启动即进验证门，卡密通过后才创建主程序
        let coordinator = RootCoordinator(window: window)
        self.coordinator = coordinator
        window.makeKeyAndVisible()
        coordinator.start()

        self.window = window
        return true
    }
}
