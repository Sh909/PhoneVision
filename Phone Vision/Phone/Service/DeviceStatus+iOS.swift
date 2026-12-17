#if os(iOS)
import Foundation
import UIKit

/// Battery level/state, sampled on the main thread (UIDevice is main-actor only) and read
/// from any thread.
final class BatteryMonitor: @unchecked Sendable {
    static let shared = BatteryMonitor()
    private let lock = NSLock()
    private var value: (percent: Int, charging: Bool) = (-1, false)

    var snapshot: (percent: Int, charging: Bool) { lock.lock(); defer { lock.unlock() }; return value }

    @MainActor
    func refresh() {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        let level = device.batteryLevel
        let charging = device.batteryState == .charging || device.batteryState == .full
        lock.lock()
        value = (level < 0 ? -1 : Int((level * 100).rounded()), charging)
        lock.unlock()
    }
}

enum DeviceThermal {
    /// ProcessInfo thermal state on the protocol scale (0 none … 4 critical, -1 unknown).
    static func protocolStatus() -> Int {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return 0
        case .fair: return 1
        case .serious: return 3
        case .critical: return 4
        @unknown default: return -1
        }
    }

    static func label() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return String(localized: "Normal")
        case .fair: return String(localized: "Tibio")
        case .serious: return String(localized: "Caliente")
        case .critical: return String(localized: "Crítico")
        @unknown default: return "?"
        }
    }
}

/// IPv4 addresses of the Wi-Fi / Ethernet interfaces, for the "connect manually" hint.
enum LocalAddresses {
    static func ipv4() -> [String] {
        var result: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let p = ptr {
            let ifa = p.pointee
            let name = String(cString: ifa.ifa_name)
            if let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
               (ifa.ifa_flags & UInt32(IFF_UP)) != 0, (ifa.ifa_flags & UInt32(IFF_LOOPBACK)) == 0,
               name.hasPrefix("en") || name.hasPrefix("bridge") {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    result.append(String(cString: host))
                }
            }
            ptr = ifa.ifa_next
        }
        return Array(Set(result)).sorted()
    }
}
#endif
