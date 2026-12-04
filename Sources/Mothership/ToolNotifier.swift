import AppKit
import MothershipCore
import UserNotifications

/// Posts a macOS notification when a tool that ran by itself found something, and reports which tool a
/// clicked notification was about.
@MainActor
final class ToolNotifier: NSObject, UNUserNotificationCenterDelegate {
    private nonisolated static let toolKey = "tool"

    /// Called with a tool's id when the user clicks its notification.
    var onOpen: ((String) -> Void)?
    private var hasAsked = false

    /// Notifications need a real app bundle; a bare executable (as in tests) has none.
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    }

    func start() -> Void {
        center?.delegate = self
    }

    func post(tool: ToolRef, name: String, count: Int) -> Void {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = name
        content.body = count == 1 ? "1 new item is waiting for you." : "\(count) new items are waiting for you."
        content.sound = .default
        content.userInfo = [Self.toolKey: tool.id]
        // One notification per tool: a newer one replaces the older, so they don't pile up.
        let request = UNNotificationRequest(identifier: tool.id, content: content, trigger: nil)
        Task {
            // Asked the first time there is something to say, not at launch.
            if !hasAsked {
                hasAsked = true
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            try? await center.add(request)
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async -> Void {
        guard let id = response.notification.request.content.userInfo[Self.toolKey] as? String else { return }
        await MainActor.run {
            NSApp.activate(ignoringOtherApps: true)
            onOpen?(id)
        }
    }

    /// Shown even while the app is in front: the user may be looking at another agent.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
