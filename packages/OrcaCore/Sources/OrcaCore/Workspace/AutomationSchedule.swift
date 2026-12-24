import Foundation

/// A cron or RRULE read back into the preset it is (automation-schedules.ts describeAutomationSchedule).
public struct AutomationSchedule: Sendable, Equatable {
  public enum Cadence: String, Sendable, CaseIterable { case hourly, daily, weekdays, weekly, custom }

  public var cadence = Cadence.custom
  public var hour = 9
  public var minute = 0
  /// 0 = Sunday … 6 = Saturday.
  public var day = 1

  public init(parsing expression: String) {
    let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
    let fields = trimmed.split(separator: " ").map(String.init)
    if fields.count == 5 {
      guard let m = Int(fields[0]), (0...59).contains(m), fields[2] == "*", fields[3] == "*" else { return }
      if fields[1] == "*", fields[4] == "*" {
        minute = m
        cadence = .hourly
        return
      }
      guard let h = Int(fields[1]), (0...23).contains(h) else { return }
      switch fields[4] {
      case "*": cadence = .daily
      case "1-5", "1,2,3,4,5": cadence = .weekdays
      case let d:
        // Cron's 7 is Sunday too.
        guard let index = Int(d), (0...7).contains(index) else { return }
        cadence = .weekly
        day = index % 7
      }
      hour = h
      minute = m
      return
    }
    var parts: [String: String] = [:]
    for part in trimmed.replacingOccurrences(of: "RRULE:", with: "").split(separator: ";") {
      let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
      if pair.count == 2 { parts[pair[0].uppercased()] = pair[1].uppercased() }
    }
    guard let freq = parts.removeValue(forKey: "FREQ"), let m = parts.removeValue(forKey: "BYMINUTE").flatMap({ Int($0) }) else { return }
    let h = parts.removeValue(forKey: "BYHOUR")
    let byDay = parts.removeValue(forKey: "BYDAY")
    // Any other part, such as INTERVAL, makes it something no preset says.
    guard parts.allSatisfy({ $0 == ("INTERVAL", "1") }) else { return }
    if freq == "HOURLY", h == nil, byDay == nil {
      minute = m
      cadence = .hourly
      return
    }
    guard let h = h.flatMap({ Int($0) }) else { return }
    let weekdays = byDay == "MO,TU,WE,TH,FR"
    if freq == "DAILY", byDay == nil {
      cadence = .daily
    } else if freq == "DAILY" || freq == "WEEKLY", weekdays {
      cadence = .weekdays
    } else if freq == "WEEKLY", let index = byDay.flatMap({ ["SU", "MO", "TU", "WE", "TH", "FR", "SA"].firstIndex(of: $0) }) {
      cadence = .weekly
      day = index
    } else {
      return
    }
    hour = h
    minute = m
  }

  /// The preset's cron; nil for a rule no preset draws.
  public var cron: String? {
    switch cadence {
    case .hourly: "\(minute) * * * *"
    case .daily: "\(minute) \(hour) * * *"
    case .weekdays: "\(minute) \(hour) * * 1-5"
    case .weekly: "\(minute) \(hour) * * \(day)"
    case .custom: nil
    }
  }

  /// A schedule never reached, which an automation that only events start carries.
  static let eventOnlyRule = "FREQ=DAILY;BYHOUR=0;BYMINUTE=0"
  static let eventOnlyStart: Double = 253_370_764_800_000
}
