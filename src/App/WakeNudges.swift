import Foundation
import UserNotifications

/// What every notification of the app shares: the alarms themselves on iOS 18 to 25
/// (`NotificationAlarmBackend`) and the nudges (`WakeNudges`) on every version.
enum AppNotifications {
    /// No snooze: tapping the notification or its only action opens the challenge, and
    /// swiping it away counts as stopping the alarm (`customDismissAction`).
    static let categoryID = "vigilia.alarm"
    static let challengeActionID = "vigilia.challenge"
    private static let nudgePrefix = "vigilia.nudge."
    /// One identifier per offset in `AlarmRules.nudgeOffsets`: a new round replaces the
    /// previous one instead of piling up in the Notification Center. They are not UUIDs,
    /// so `NotificationAlarmBackend` never mistakes them for alarms.
    static let nudgeIdentifiers = AlarmRules.nudgeOffsets.indices.map { "\(nudgePrefix)\($0)" }

    static func isNudge(_ identifier: String) -> Bool {
        identifier.hasPrefix(nudgePrefix)
    }

    static func registerCategory(on center: UNUserNotificationCenter) {
        let challenge = UNNotificationAction(
            identifier: challengeActionID,
            title: "Resolver reto",
            options: [.foreground],
            icon: UNNotificationActionIcon(systemImageName: "brain.head.profile"))
        center.setNotificationCategories([
            UNNotificationCategory(identifier: categoryID, actions: [challenge], intentIdentifiers: [], options: [.customDismissAction]),
        ])
    }
}

extension AlarmAuthorization {
    init(_ status: UNAuthorizationStatus) {
        switch status {
        case .authorized, .ephemeral:
            self = .authorized
        case .denied:
            self = .denied
        case .notDetermined, .provisional:
            // Provisional notifications arrive silently: not good enough for an alarm.
            self = .notDetermined
        @unknown default:
            self = .denied
        }
    }
}

/// Urgent (time-sensitive) notifications that arrive seconds after the alarm is stopped
/// without the challenge, or the challenge is left for another app, and keep coming
/// until the alarm rings again (`AlarmRules.nudgeOffsets`). Each one lights up the screen
/// and plays the day's sound once more, so stopping the alarm buys no quiet minute.
///
/// They come alongside AlarmKit on iOS 26 or later (which needs the notifications
/// permission on top of the alarms one) and alongside the alarm notifications on iOS 18
/// to 25. They never show while the app is on screen: the challenge already is.
@MainActor
final class WakeNudges: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()

    /// `handlesResponses` makes it the notification center's delegate. On iOS 18 to 25
    /// `NotificationAlarmBackend` is, and it handles the nudges along with the alarms.
    /// Must run before the app finishes launching, so that the actions of a nudge that
    /// launched the app reach the delegate (see `AppDelegate`).
    init(handlesResponses: Bool) {
        super.init()
        if handlesResponses {
            center.delegate = self
            AppNotifications.registerCategory(on: center)
        }
    }

    func authorization() async -> AlarmAuthorization {
        AlarmAuthorization(await center.notificationSettings().authorizationStatus)
    }

    /// iOS asks only once; after that only the Settings app changes the answer.
    func requestAuthorizationIfNeeded() async -> AlarmAuthorization {
        if await authorization() == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
        return await authorization()
    }

    /// A new round, `AlarmRules.nudgeOffsets` from now, in place of any earlier one.
    func schedule(sound: String?, isTest: Bool) async {
        cancel()
        for (index, offset) in AlarmRules.nudgeOffsets.enumerated() {
            let text = Self.text(index: index, isTest: isTest)
            let content = UNMutableNotificationContent()
            content.title = text.title
            content.body = text.body
            if let sound {
                content.sound = UNNotificationSound(named: UNNotificationSoundName(rawValue: sound))
            } else {
                content.sound = .default
            }
            content.categoryIdentifier = AppNotifications.categoryID
            content.threadIdentifier = AppNotifications.categoryID
            content.interruptionLevel = .timeSensitive
            content.relevanceScore = 1
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: offset, repeats: false)
            try? await center.add(UNNotificationRequest(
                identifier: AppNotifications.nudgeIdentifiers[index], content: content, trigger: trigger))
        }
    }

    /// The pending ones and those still in the Notification Center: the app is on screen,
    /// or the challenge is done.
    func cancel() {
        center.removePendingNotificationRequests(withIdentifiers: AppNotifications.nudgeIdentifiers)
        center.removeDeliveredNotifications(withIdentifiers: AppNotifications.nudgeIdentifiers)
    }

    private static func text(index: Int, isTest: Bool) -> (title: String, body: String) {
        if index == 0 {
            return (isTest ? "Prueba: detuviste la alarma, pero no el reto" : "Detuviste la alarma, pero no el reto",
                    "Sigue sonando hasta que lo completes. Toca aquí para hacerlo.")
        }
        return (isTest ? "Prueba: el reto sigue pendiente" : "¡Despierta! El reto sigue pendiente",
                "La alarma no se apaga hasta que completes el reto. Toca aquí para hacerlo.")
    }

    // MARK: - UNUserNotificationCenterDelegate (iOS 26 or later)

    /// With the app on screen the challenge is already there.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        []
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let action = response.actionIdentifier
        await didReceive(action: action)
    }

    private func didReceive(action: String) async {
        if action == UNNotificationDismissActionIdentifier {
            // Swiped away: as good as stopping the alarm, so another round comes.
            await AlarmController.shared.alarmStoppedFromSystemUI()
        } else {
            AlarmController.shared.openChallengeFromAlarm()
        }
    }
}
