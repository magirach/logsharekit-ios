import Foundation

#if canImport(UIKit) && canImport(UserNotifications)
import UIKit
import UserNotifications

@MainActor
final class PushNotificationManager {
    static let shared = PushNotificationManager()

    private var hasBootstrapped = false

    private init() {}

    func bootstrapIfNeeded(settings: LogStreamerNotificationSettings) {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true

        if settings.requestAuthorizationOnInitialize {
            UNUserNotificationCenter.current().requestAuthorization(options: settings.authorizationOptions.unOptions) { _, error in
                if let error {
                    print("LogStreamer notification authorization failed: \(error.localizedDescription)")
                }
                guard settings.registerForRemoteNotificationsOnInitialize else { return }
                Task { @MainActor in
                    UIApplication.shared.registerForRemoteNotifications()
                }
            }
            return
        }

        guard settings.registerForRemoteNotificationsOnInitialize else { return }
        UIApplication.shared.registerForRemoteNotifications()
    }
}

private extension LogStreamerNotificationAuthorizationOptions {
    var unOptions: UNAuthorizationOptions {
        var options: UNAuthorizationOptions = []
        if contains(.alert) {
            options.insert(.alert)
        }
        if contains(.badge) {
            options.insert(.badge)
        }
        if contains(.sound) {
            options.insert(.sound)
        }
        return options
    }
}
#else
@MainActor
final class PushNotificationManager {
    static let shared = PushNotificationManager()

    private init() {}

    func bootstrapIfNeeded(settings: LogStreamerNotificationSettings) {}
}
#endif
