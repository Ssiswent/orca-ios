import Foundation

/// One bar of a provider's usage, in the desktop's order (usage-provider-windows.ts getUsageWindowSections).
public struct UsageSection: Sendable, Equatable {
  public enum Label: Sendable, Equatable {
    /// Named by its length.
    case minutes(Int)
    case fable
    case mcp
    case name(String)
    /// A window of a pool that has several; a length of 0 falls back to the window's own name.
    case pool(group: String, minutes: Int, windowName: String?)
  }

  public var label: Label
  public var window: UsageWindow?
  /// Its name takes a line of its own.
  public var isPool: Bool
}

extension ProviderUsage {
  /// `showsEmpty` keeps the 5-hour and 7-day bars of a login with nothing read yet.
  public static func sections(of usage: ProviderUsage?, showsEmpty: Bool) -> [UsageSection] {
    guard let usage else {
      return showsEmpty
        ? [UsageSection(label: .minutes(300), window: nil, isPool: false), UsageSection(label: .minutes(10_080), window: nil, isPool: false)]
        : []
    }
    let empty = showsEmpty && !usage.hasUsageData
    return usage.allSections.filter { empty || $0.window != nil }
  }

  private var allSections: [UsageSection] {
    func plain(_ window: UsageWindow?, _ fallback: Int) -> UsageSection {
      UsageSection(label: .minutes(window.map { $0.windowMinutes > 0 ? $0.windowMinutes : fallback } ?? fallback), window: window, isPool: false)
    }
    guard !buckets.isEmpty else {
      var sections = [plain(session, 300), plain(weekly, 10_080)]
      if let fableWeekly { sections.append(UsageSection(label: .fable, window: fableWeekly, isPool: false)) }
      if let monthly {
        sections.append(provider == "zcode" ? UsageSection(label: .mcp, window: monthly, isPool: false) : plain(monthly, 43_200))
      }
      return sections
    }
    let groups = Set(buckets.compactMap(\.group))
    var sections = orderedBuckets.map { bucket in
      UsageSection(
        label: bucket.group.map {
          .pool(group: Self.poolName($0, among: groups), minutes: bucket.window.windowMinutes, windowName: bucket.windowName)
        } ?? .name(bucket.name), window: bucket.window, isPool: true)
    }
    // Cursor's plan total repeats its model pools.
    let cursorPools = provider == "cursor" && buckets.contains { ["Cursor Models", "Other Models"].contains($0.name) }
    if let monthly, !cursorPools { sections.append(plain(monthly, 43_200)) }
    // The rollup is dropped when it repeats a weekly pool already listed.
    let repeats = weekly.map { weekly in
      buckets.contains {
        $0.window.windowMinutes == 10_080 && $0.window.usedPercent == weekly.usedPercent && $0.window.resetsAt == weekly.resetsAt
      }
    } ?? false
    if !repeats, provider != "copilot" { sections.append(plain(weekly, 10_080)) }
    return sections
  }

  /// A pool's windows together, the shortest first; pools stay where the provider first lists them.
  private var orderedBuckets: [UsageBucket] {
    var starts: [String: Int] = [:]
    return buckets.enumerated().map { index, bucket in
      let start = bucket.group.map { starts[$0] ?? index } ?? index
      if let group = bucket.group { starts[group] = start }
      return (index, start, bucket)
    }.sorted { (a: (Int, Int, UsageBucket), b: (Int, Int, UsageBucket)) in
      if a.1 != b.1 { return a.1 < b.1 }
      // An unknown length sorts last.
      let lengths = [a, b].map { $0.2.window.windowMinutes == 0 ? Int.max : $0.2.window.windowMinutes }
      return lengths[0] != lengths[1] ? lengths[0] < lengths[1] : a.0 < b.0
    }.map(\.2)
  }

  /// "Gemini Pro and Flash models" reads "Gemini Pro/Flash", unless another pool would read the same.
  static func poolName(_ group: String, among groups: Set<String>) -> String {
    func short(_ group: String) -> String {
      let text = group.replacing(/\s+models$/.ignoresCase(), with: "").replacing(/\s+and\s+/.ignoresCase(), with: "/")
        .trimmingCharacters(in: .whitespaces)
      return text.isEmpty ? group : text
    }
    let name = short(group)
    let taken = groups.contains { $0 != group && ($0 == name || short($0) == name) }
    return taken ? group : name
  }
}
