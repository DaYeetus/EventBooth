import SwiftUI
import UIKit

@main
struct SonnysApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        Pref.registerDefaults()
        #if DEBUG
        Demo.prepareIfNeeded()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(Library.shared)
                .environmentObject(PlaySession.shared)
                .environmentObject(ImportCenter.shared)
                .preferredColorScheme(.dark)
                .onOpenURL { ImportCenter.shared.enqueue([$0]) }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if session.role == .windowExternalDisplayNonInteractive {
            let c = UISceneConfiguration(name: "Tv", sessionRole: session.role)
            c.delegateClass = TVSceneDelegate.self
            return c
        }
        return UISceneConfiguration(name: nil, sessionRole: session.role)
    }
}
