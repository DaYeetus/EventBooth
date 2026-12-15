import SwiftUI
import UIKit
import UserNotifications

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { @MainActor in await AppState.shared.didRegister(token: hex) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Task { @MainActor in AppState.shared.lastError = "Pushmeldingen aanmelden mislukt: \(error.localizedDescription)" }
    }

    // Melding terwijl de app open is: toch tonen (met geluid) en de lijst verversen
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        Task { @MainActor in await AppState.shared.refresh() }
        return [.banner, .list, .sound, .badge]
    }

    // Op een melding getikt: dat apparaat openen
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let id = (info["device_id"] as? Int) ?? (info["device_id"] as? NSNumber)?.intValue
        await MainActor.run {
            if let id { AppState.shared.openDeviceId = id }
        }
        await AppState.shared.refresh()
    }
}

@main
struct BoothMonitorApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var state = AppState.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if state.loggedIn {
                    MainView()
                } else {
                    LoginView()
                }
            }
            .environmentObject(state)
            .task {
                if state.loggedIn { await state.setupPush() }
            }
            .onChange(of: phase) { _, p in
                if p == .active { Task { await state.refresh() } }
            }
        }
    }
}

struct MainView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        TabView {
            DevicesView()
                .tabItem { Label("Apparaten", systemImage: "rectangle.on.rectangle") }
                .badge(state.devices.reduce(0) { $0 + $1.errorCount })
            SettingsView()
                .tabItem { Label("Meldingen", systemImage: "bell.badge") }
        }
    }
}
