import Foundation

/// Pure launch/wake reconciliation for snoozed threads and reminders
/// (INB-08, SCH-03).
///
/// Input is the full active set from `fetchDueSnoozes`-style queries; the
/// plan lists which records to fulfill. The caller applies the plan through
/// the normal upsert APIs, so snoozed threads resurface after relaunch and
/// due reminders surface once — with no hidden state left behind.
public enum SnoozeReconciler {

    public struct Plan: Equatable, Sendable {
        /// Snooze record IDs whose wake time has passed: the thread must
        /// reappear in the mailbox and the snooze row must be closed out.
        public var snoozeIDsToFulfill: [String]
        /// Reminder record IDs that came due: surface once, then close.
        public var reminderIDsToFulfill: [String]

        public init(snoozeIDsToFulfill: [String] = [], reminderIDsToFulfill: [String] = []) {
            self.snoozeIDsToFulfill = snoozeIDsToFulfill
            self.reminderIDsToFulfill = reminderIDsToFulfill
        }

        public var isEmpty: Bool {
            snoozeIDsToFulfill.isEmpty && reminderIDsToFulfill.isEmpty
        }
    }

    public static func reconcile(
        activeSnoozes: [SnoozeRecord],
        activeReminders: [ReminderRecord],
        now: Date
    ) -> Plan {
        let dueSnoozes = activeSnoozes
            .filter { $0.status == "active" && $0.wakeAt <= now }
            .sorted { $0.wakeAt < $1.wakeAt }
        let dueReminders = activeReminders
            .filter { $0.status == "active" && $0.dueAt <= now }
            .sorted { $0.dueAt < $1.dueAt }
        return Plan(
            snoozeIDsToFulfill: dueSnoozes.map(\.id),
            reminderIDsToFulfill: dueReminders.map(\.id)
        )
    }
}
