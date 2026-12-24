import Foundation

/// The network the phone is on, told apart without its name: iOS gives no SSID, so a local /24 stands in for it
/// (transport/connection/host-path-memory.ts).
public struct NetworkFingerprint: Sendable, Equatable {
  /// `192.168.1` on a network a desktop could share; nil on cellular, whose addresses churn.
  public var local: String?
  /// The first address in use, to notice a change the system reports as nothing new.
  public var address: String?

  public var key: String { local.map { "lan:\($0)" } ?? "cellular" }

  public static func current() -> NetworkFingerprint {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return NetworkFingerprint() }
    defer { freeifaddrs(list) }
    var found: [String: String] = [:]
    for entry in sequence(first: list, next: { $0?.pointee.ifa_next }) {
      guard let interface = entry?.pointee, let address = interface.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
        Int32(interface.ifa_flags) & IFF_UP != 0, Int32(interface.ifa_flags) & IFF_LOOPBACK == 0
      else { continue }
      var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
      else { continue }
      let text = String(decoding: host.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
      let name = String(cString: interface.ifa_name)
      if !text.hasPrefix("169.254."), found[name] == nil { found[name] = text }
    }
    return NetworkFingerprint(interfaces: found)
  }

  init() {}

  init(interfaces: [String: String]) {
    let lan = interfaces.filter { $0.key.hasPrefix("en") }.min { $0.key < $1.key }?.value
    local = lan.map { $0.split(separator: ".").prefix(3).joined(separator: ".") }
    address = lan ?? interfaces.min { $0.key < $1.key }?.value
  }
}

/// Which path last worked for a host, and on which network, across launches.
public struct HostPathMemory: Sendable {
  private let key: String
  private var defaults: UserDefaults { .standard }

  public init(hostId: UUID) {
    key = "orca.hostPath." + hostId.uuidString
  }

  /// The path to lead with on this network; nil when nothing is known about it.
  public func path(on network: NetworkFingerprint = .current(), endpoint: String) -> ConnectionPath? {
    let saved = defaults.stringArray(forKey: key)
    if let saved, saved.count == 2, saved[1] == network.key { return ConnectionPath(rawValue: saved[0]) }
    // A home address is out of reach on cellular, so the wait for it would be for nothing.
    return network.local == nil && HostEndpoint.isPrivate(endpoint) ? .relay : nil
  }

  public func record(_ path: ConnectionPath, on network: NetworkFingerprint = .current()) {
    defaults.set([path.rawValue, network.key], forKey: key)
  }

  public func forget() {
    defaults.removeObject(forKey: key)
  }
}
