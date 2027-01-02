import Foundation
import GRDB
import UserNotifications

/// Schedules the daily expense reminder.
///
/// Ports `src/services/notificationService.ts`. The source's order is preserved:
/// request permission → cancel anything already scheduled → clear or schedule.
///
/// Two details carried over deliberately:
/// * the notification copy is the source's (`"Reminder 💰"` / the body below);
/// * a refused permission is reported rather than swallowed. The source only logs
///   it, which leaves the settings row claiming a reminder that will never
///   arrive, so the outcome is surfaced here as `.permissionDenied`.
///
/// Storing the preference is the caller's job, as it is in the source (the
/// `handleNotificationChange` hook writes `notification_pref` itself and then
/// calls `scheduleReminder`). `SettingsViewModel.selectReminder` does the same.
enum NotificationService {
    static let reminderTitle = "Reminder 💰"
    static let reminderBody = "Don't forget to add your expenses for today!"

    /// Builds a smart end-of-day reminder message mirroring `jayledger`'s `buildSmartDailyReminderBody`.
    static func buildSmartDailyReminderBody(
        spentToday: Double,
        itemCount: Int,
        dailyLimitRemaining: Double? = nil
    ) -> String {
        guard itemCount > 0 else { return reminderBody }
        let itemsLabel = itemCount == 1 ? "1 item" : "\(itemCount) items"
        var body = "Today: \(AppFormat.currency(spentToday)) spent (\(itemsLabel))"
        if let remaining = dailyLimitRemaining {
            let prefix = remaining < 0 ? "-" : ""
            body += " · \(prefix)\(AppFormat.currency(abs(remaining))) left in daily limit"
        }
        return body
    }

    /// #20 Smart Daily Reminder Summary with optional on-device AI tone.
    static func buildPolishedDailyReminderBody(
        spentToday: Double,
        itemCount: Int,
        dailyLimitRemaining: Double? = nil
    ) async -> String {
        let base = buildSmartDailyReminderBody(
            spentToday: spentToday,
            itemCount: itemCount,
            dailyLimitRemaining: dailyLimitRemaining
        )
        if OnDeviceAIService.isActive(), let polished = await OnDeviceAIService.polishDailyReminder(baseSummary: base) {
            return polished
        }
        return base
    }
    /// A fixed identifier: only one reminder is ever scheduled, and the source
    /// clears every pending request before adding the new one.
    static let requestIdentifier = "jmoney.daily.reminder"

    enum Outcome: Equatable {
        /// The daily reminder was scheduled.
        case scheduled
        /// The choice was `None`; the preference key was removed and any pending
        /// reminder cancelled.
        case cleared
        /// Permission was refused, so nothing was scheduled or cancelled. The
        /// preference was still recorded.
        case permissionDenied
    }

    /// `scheduleReminder(timeOfDay)`.
    @discardableResult
    static func schedule(
        _ preference: ReminderPreference,
        center: UNUserNotificationCenter = .current()
    ) async -> Outcome {
        // 1. Permission (the source re-requests on every change).
        var authorized = await isAuthorized(center)
        if !authorized {
            authorized =
                (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        }

        // 2. The source returns here when permission was refused, leaving any
        //    pending request in place.
        guard authorized else { return .permissionDenied }

        // 3. Cancel whatever was scheduled before (the source cancels all).
        center.removeAllPendingNotificationRequests()

        guard let time = preference.scheduleTime else { return .cleared }

        let content = UNMutableNotificationContent()
        content.title = reminderTitle
        content.body = reminderBody
        content.sound = .default

        var components = DateComponents()
        components.hour = time.hour
        components.minute = time.minute
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
        let request = UNNotificationRequest(
            identifier: requestIdentifier,
            content: content,
            trigger: trigger
        )

        do {
            try await center.add(request)
            return .scheduled
        } catch {
            return .permissionDenied
        }
    }

    /// Cancels the reminder without touching the stored preference. Not part of
    /// the source (nothing there cancels on sign-out); exported for completeness.
    static func cancelPending(center: UNUserNotificationCenter = .current()) {
        center.removePendingNotificationRequests(withIdentifiers: [requestIdentifier])
    }

    static let budgetAlertThresholdKey = "budget_alert_threshold"

    enum BudgetAlertThreshold: Int, CaseIterable, Identifiable {
        case off = 0
        case seventy = 70
        case eighty = 80
        case ninety = 90
        case hundred = 100

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .off: return "Off"
            case .seventy: return "70% (& 100%)"
            case .eighty: return "80% (& 100%)"
            case .ninety: return "90% (& 100%)"
            case .hundred: return "100% only"
            }
        }

        static func stored(in defaults: UserDefaults = .standard) -> BudgetAlertThreshold {
            BudgetAlertThreshold(rawValue: defaults.integer(forKey: budgetAlertThresholdKey)) ?? .off
        }

        static func save(_ value: BudgetAlertThreshold, in defaults: UserDefaults = .standard) {
            defaults.set(value.rawValue, forKey: budgetAlertThresholdKey)
        }
    }

    /// Requests OS notification permission without touching Daily Reminders.
    static func requestPermission(center: UNUserNotificationCenter = .current()) async -> Bool {
        if await isAuthorized(center) { return true }
        return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// Fires an immediate local notification when a budget crosses the configured threshold or 100% spent.
    /// Silently no-ops if notification permission isn't already granted.
    static func notifyBudgetThreshold(
        budgetName: String,
        percentUsed: Double,
        spent: Double,
        limit: Double,
        minThreshold: Int = 80,
        center: UNUserNotificationCenter = .current()
    ) async {
        let rounded = Int(percentUsed.rounded())
        guard rounded >= minThreshold, await isAuthorized(center) else { return }

        let isExceeded = rounded >= 100
        let content = UNMutableNotificationContent()
        content.title = isExceeded
            ? "Budget Exceeded: \(budgetName)"
            : "Budget Alert: \(budgetName)"
        let spentText = AppFormat.currency(spent)
        let limitText = AppFormat.currency(limit)
        content.body = isExceeded
            ? "Spent \(spentText) of \(limitText) (\(rounded)%)."
            : "Reached \(rounded)% (\(spentText) of \(limitText))."
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "jmoney.budget.threshold.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        try? await center.add(request)
    }

    /// Checks active budgets for the given month and fires at most one local notification
    /// per budget/period/threshold (configured threshold and 100%+).
    static func checkBudgetThresholds(
        userId: String,
        pool: DatabasePool,
        referenceDate: Date = Date(),
        defaults: UserDefaults = .standard,
        center: UNUserNotificationCenter = .current()
    ) async {
        let configured = BudgetAlertThreshold.stored(in: defaults).rawValue
        guard configured > 0 else { return }

        let monthRange = BudgetService.monthRange(for: referenceDate)
        guard
            let budgets = try? await pool.read({ db in
                try BudgetService.budgetsWithSpending(
                    userId: userId,
                    monthRange: monthRange,
                    sortKey: .name,
                    ascending: true,
                    in: db
                )
            })
        else { return }

        for item in budgets {
            guard item.amount > 0 else { continue }
            let percentUsed = (item.spent / item.amount) * 100.0
            let threshold: Int? = percentUsed >= 100 ? 100 : (percentUsed >= Double(configured) ? configured : nil)
            guard let threshold else { continue }

            let key = "budget_alert_sent_\(item.id):\(monthRange.startDateString):\(threshold)"
            guard !defaults.bool(forKey: key) else { continue }

            await notifyBudgetThreshold(
                budgetName: item.name,
                percentUsed: percentUsed,
                spent: item.spent,
                limit: item.amount,
                minThreshold: configured,
                center: center
            )
            defaults.set(true, forKey: key)
        }
    }

    private static func isAuthorized(_ center: UNUserNotificationCenter) async -> Bool {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        default: return false
        }
    }
}
