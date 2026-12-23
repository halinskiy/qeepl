import AppKit
import Darwin
import SystemConfiguration

/// How busy a Mac is (0.4.164), for agents choosing where to run a build:
/// 24.11 Air sat at load ~700 under a simulator and Flutter while Pro idled,
/// and Qeepl builds there took 20 minutes. Measured here every 15 s
/// (`MemoryWatch`), sent to the other Mac as the `load` event, read by
/// agents with IPC `load` / MCP `qeepl_load`.
struct MacLoad: Equatable {
    var name: String
    var load1: Double
    var load5: Double
    var cores: Int
    /// Free, inactive, purgeable and speculative pages: what a build can get
    /// without pushing anything to swap.
    var availableBytes: UInt64
    var totalBytes: UInt64
    /// Claude terminals of this Mac working (or asking) right now.
    var agentsWorking: Int
    var thermal: String
    var at: Date
    /// Bonjour name for ssh and rsync (`Studio.local`, 0.4.168): an
    /// agent copies a project that is not in git there before a remote run.
    var host: String? = nil
    /// Seconds since the person last touched this Mac (0.4.179): the
    /// Telegram bot on the other Mac writes only while both are untouched.
    var idle: Double? = nil
    /// Its battery, shown in the Mac chip of its windows on
    /// the other Mac; nil without one or from a Qeepl before 0.4.219.
    var battery: MacBattery? = nil

    /// Runnable threads per core over the last minute: 1 is a full Mac.
    var perCore: Double { cores > 0 ? load1 / Double(cores) : load1 }

    /// One number to compare two Macs: per-core load, plus a full point when
    /// memory is short (a build would swap) and half when it runs hot.
    var score: Double {
        var s = perCore
        if availableBytes < 3 << 30 { s += 1 }
        if thermal == "serious" || thermal == "critical" { s += 0.5 }
        return s
    }

    static func measure(name: String = RemoteBridge.advertisedName, agentsWorking: Int) -> MacLoad {
        var avg = [Double](repeating: 0, count: 3)
        _ = getloadavg(&avg, 3)
        let (available, total) = memory()
        return MacLoad(name: name, load1: avg[0], load5: avg[1], cores: ProcessInfo.processInfo.activeProcessorCount,
                       availableBytes: available, totalBytes: total, agentsWorking: agentsWorking,
                       thermal: ResourceStats.thermalName(), at: Date(), host: localHost, idle: PersonIdle.seconds(),
                       battery: MacBattery.read())
    }

    /// This Mac's Bonjour name, `Studio.local`.
    static var localHost: String? {
        guard let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !name.isEmpty else { return nil }
        return name + ".local"
    }

    private static func memory() -> (available: UInt64, total: UInt64) {
        let total = ProcessInfo.processInfo.physicalMemory
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return (0, total) }
        let pages = UInt64(stats.free_count) + UInt64(stats.inactive_count) + UInt64(stats.purgeable_count)
            + UInt64(stats.speculative_count)
        return (pages * UInt64(vm_kernel_page_size), total)
    }

    var dict: [String: Any] {
        ["name": name, "load1": (load1 * 100).rounded() / 100, "load5": (load5 * 100).rounded() / 100,
         "cores": cores, "perCore": (perCore * 100).rounded() / 100,
         "availableGB": (Double(availableBytes) / 1_073_741_824 * 10).rounded() / 10,
         "totalGB": (Double(totalBytes) / 1_073_741_824).rounded(),
         "availableBytes": availableBytes, "totalBytes": totalBytes,
         "agentsWorking": agentsWorking, "thermal": thermal, "at": at.timeIntervalSince1970]
            .merging(host.map { ["host": $0] } ?? [:]) { $1 }
            .merging(idle.map { ["idle": ($0).rounded()] } ?? [:]) { $1 }
            .merging(battery.map { ["battery": $0.dict] } ?? [:]) { $1 }
    }

    init(name: String, load1: Double, load5: Double, cores: Int, availableBytes: UInt64, totalBytes: UInt64,
         agentsWorking: Int, thermal: String, at: Date, host: String? = nil, idle: Double? = nil,
         battery: MacBattery? = nil) {
        self.name = name; self.load1 = load1; self.load5 = load5; self.cores = cores
        self.availableBytes = availableBytes; self.totalBytes = totalBytes
        self.agentsWorking = agentsWorking; self.thermal = thermal; self.at = at; self.host = host
        self.idle = idle; self.battery = battery
    }

    init?(dict d: [String: Any]) {
        guard let name = d["name"] as? String, let load1 = (d["load1"] as? NSNumber)?.doubleValue,
              let cores = (d["cores"] as? NSNumber)?.intValue else { return nil }
        self.init(name: name, load1: load1, load5: (d["load5"] as? NSNumber)?.doubleValue ?? load1, cores: cores,
                  availableBytes: (d["availableBytes"] as? NSNumber)?.uint64Value ?? 0,
                  totalBytes: (d["totalBytes"] as? NSNumber)?.uint64Value ?? 0,
                  agentsWorking: (d["agentsWorking"] as? NSNumber)?.intValue ?? 0,
                  thermal: d["thermal"] as? String ?? "?",
                  at: Date(timeIntervalSince1970: (d["at"] as? NSNumber)?.doubleValue ?? Date().timeIntervalSince1970),
                  host: d["host"] as? String, idle: (d["idle"] as? NSNumber)?.doubleValue,
                  battery: MacBattery(dict: d["battery"] as? [String: Any]))
    }

    /// Which Mac takes the heavy job: the other one only when it is clearly
    /// lighter, since moving work costs a push and a pull.
    static func lighter(here: MacLoad, other: MacLoad?) -> String {
        guard let other else { return "here" }
        return other.score + 0.25 < here.score ? "other" : "here"
    }
}

extension CanvasViewController {
    /// This Mac's own Claude terminals that work or wait for the person.
    var agentsWorkingHere: Int {
        canvasWindows.filter { w in
            guard w.kind == .terminal, !w.isClosing else { return false }
            switch w.agentState { case .working, .asking: return true; default: return false }
        }.count
    }

    /// IPC `load`: both Macs and which one should take heavy work.
    func loadReply() -> [String: Any] {
        let here = MacLoad.measure(agentsWorking: agentsWorkingHere)
        var reply: [String: Any] = ["ok": true, "here": here.dict]
        let other = RemoteClient.shared.hostLoad
        if let other {
            var d = other.dict
            d["ageSeconds"] = Int(Date().timeIntervalSince(other.at))
            reply["other"] = d
        } else {
            reply["otherNote"] = RemoteClient.shared.connectedHost == nil
                ? "not connected to the other Mac (Remote > Connect)"
                : "no load from \(RemoteClient.shared.connectedHost!) yet: it runs an older Qeepl or just connected"
        }
        reply["lighter"] = MacLoad.lighter(here: here, other: other)
        return reply
    }
}

/// How long nobody touched this Mac: mouse, keys, trackpad (0.4.179).
enum PersonIdle {
    static func seconds() -> Double {
        let kinds: [CGEventType] = [.mouseMoved, .keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel, .flagsChanged]
        return kinds.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
    }
}

/// A busy Mac waits longer for everything (0.4.503). 23.12 the Air booted
/// an iOS simulator (load 500 on 10 cores) just as Qeepl updated itself:
/// the pty keeper answered 20 to 30 s late, Qeepl took it for gone and
/// started five working agents anew, and every waking terminal said
/// "Claude did not start" while Claude came up two minutes later.
extension MacLoad {
    static let busyAbove = 3.0

    /// Runnable threads per core over the last minute, measured now.
    static var nowPerCore: Double {
        var avg = [Double](repeating: 0, count: 3)
        guard getloadavg(&avg, 3) > 0 else { return 0 }
        return avg[0] / Double(coresNow)
    }

    static var coresNow: Int { max(1, ProcessInfo.processInfo.activeProcessorCount) }

    /// How many times longer a wait on a Mac this busy is.
    static func patience(perCore: Double) -> Double { perCore > busyAbove ? 8 : 1 }
}
