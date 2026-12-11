import AppKit
import IOKit.ps

/// A Mac's battery ("how much charge the other MacBook has").
/// Read with the load every 15 s and sent to the other Mac inside `load`;
/// its windows there show it in the Mac chip. Nil on a Mac without a battery.
struct MacBattery: Equatable {
    var percent: Int
    /// Taking charge now (plugged in and not full yet).
    var charging: Bool
    /// On the adapter, charging or not.
    var plugged: Bool
    /// To empty on battery, to full while charging; nil while macOS is still
    /// estimating.
    var minutesLeft: Int?

    /// Low enough to show it: 20% or less and not plugged in.
    var isLow: Bool { percent <= 20 && !plugged }

    static func read() -> MacBattery? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = d[kIOPSCurrentCapacityKey] as? Int,
                  let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            let charging = d[kIOPSIsChargingKey] as? Bool ?? false
            let minutes = d[charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int
            return MacBattery(percent: min(100, Int((Double(current) / Double(max) * 100).rounded())),
                              charging: charging,
                              plugged: d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue,
                              minutesLeft: minutes.flatMap { $0 > 0 ? $0 : nil })
        }
        return nil
    }

    var dict: [String: Any] {
        var d: [String: Any] = ["percent": percent, "charging": charging, "plugged": plugged]
        if let minutesLeft { d["minutes"] = minutesLeft }
        return d
    }

    init(percent: Int, charging: Bool, plugged: Bool, minutesLeft: Int? = nil) {
        self.percent = percent; self.charging = charging; self.plugged = plugged; self.minutesLeft = minutesLeft
    }

    init?(dict d: [String: Any]?) {
        guard let d, let percent = (d["percent"] as? NSNumber)?.intValue else { return nil }
        self.init(percent: percent, charging: d["charging"] as? Bool ?? false, plugged: d["plugged"] as? Bool ?? false,
                  minutesLeft: (d["minutes"] as? NSNumber)?.intValue)
    }

    /// "57% · 5 h 12 min left", "33% · charging", "100% · on power".
    var words: String {
        var parts = ["\(percent)%"]
        if charging {
            parts.append(minutesLeft.map { L("charging, full in %@", Self.duration($0)) } ?? L("charging"))
        } else if plugged {
            parts.append(L("on power"))
        } else if let minutesLeft {
            parts.append(L("%@ left", Self.duration(minutesLeft)))
        }
        return parts.joined(separator: " · ")
    }

    static func duration(_ minutes: Int) -> String {
        minutes >= 60 ? L("%d h %d min", minutes / 60, minutes % 60) : L("%d min", minutes)
    }
}

extension CanvasViewController {
    /// The other Mac's battery in the Mac chip of its windows here, from its
    /// last `load` (every 15 s). A Mac that went quiet for 90 s, has no
    /// battery or runs an older Qeepl shows its laptop again.
    func showHostBatteries() {
        let load = RemoteClient.shared.hostLoad
        for w in canvasWindows where w.isMirror {
            w.hostBattery = load.flatMap { w.hostBadge == $0.name ? $0.battery : nil }
        }
    }
}
