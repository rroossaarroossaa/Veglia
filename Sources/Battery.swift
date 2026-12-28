// Battery: what the charge is, and when to warn. No menus, no network, so it can be tested.

import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

struct PowerReading {
    var onBattery: Bool
    var percent: Int
    var lidClosed: Bool
}

/// One warning per threshold while the Mac runs on battery and Veglia keeps it awake.
/// Plugging the charger in starts the count again.
struct BatteryAlerts {
    static let thresholds = [40, 30, 20, 15]
    private var lowest = Int.max

    /// The threshold just reached, or nil. Starting at 25 % gives one warning, not two.
    mutating func step(_ reading: PowerReading?, holding: Bool) -> Int? {
        guard let r = reading else { return nil }
        guard r.onBattery else { lowest = Int.max; return nil }
        guard holding, let reached = Self.thresholds.filter({ r.percent <= $0 }).min(),
              reached < lowest else { return nil }
        lowest = reached
        return reached
    }
}

enum Power {
    private static func rootDomain(_ key: String) -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool
    }

    /// nil on a Mac without a battery.
    static func read() -> PowerReading? {
        #if TESTING
        // "percent battery|charger open|closed" in a file stands in for the real battery.
        if let path = ProcessInfo.processInfo.environment["VEGLIA_FAKE_BATTERY"] {
            let w = ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").split(whereSeparator: { $0.isWhitespace })
            guard w.count == 3, let p = Int(w[0]) else { return nil }
            return PowerReading(onBattery: w[1] == "battery", percent: p, lidClosed: w[2] == "closed")
        }
        #endif
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let now = d[kIOPSCurrentCapacityKey] as? Int,
                  let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return PowerReading(onBattery: d[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue,
                                percent: now * 100 / max, lidClosed: rootDomain("AppleClamshellState") ?? false)
        }
        return nil
    }

    static var sleepDisabled: Bool {
        #if TESTING
        return false
        #else
        return rootDomain("SleepDisabled") ?? false
        #endif
    }

    static func sleepNow() {
        #if TESTING
        print("TEST sleepNow"); fflush(stdout)
        #else
        let port = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))
        guard port != 0 else { return }
        IOPMSleepSystem(port)
        IOServiceClose(port)
        #endif
    }
}
