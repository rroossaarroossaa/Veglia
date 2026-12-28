// Closed-lid safety.
//
// A closed Mac on battery is put to sleep at 15 %: first the last warning on every channel,
// then a minute to plug the charger in. Open the lid or connect the charger and Veglia goes
// back to holding. Plain values in and out, so it can be tested.

import Foundation

struct LidGuard {
    static let sleepAt = 15
    static let grace: TimeInterval = 60

    enum Action { case none, announce, sleep }

    private(set) var paused = false
    private var announcedAt: Date?

    /// `working`: the lid mode is on and something wants the Mac awake.
    mutating func step(_ reading: PowerReading?, working: Bool, now: Date) -> Action {
        // An unreadable battery changes nothing.
        guard let r = reading else { return .none }
        guard working, r.onBattery, r.lidClosed, r.percent <= Self.sleepAt else {
            paused = false
            announcedAt = nil
            return .none
        }
        if paused { return .none }
        guard let announced = announcedAt else { announcedAt = now; return .announce }
        guard now.timeIntervalSince(announced) >= Self.grace else { return .none }
        paused = true
        return .sleep
    }
}
