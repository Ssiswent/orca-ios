import OrcaCore
import UIKit

/// The When group both automation editors draw (automations/BotAutomationWhenRows.tsx).
@MainActor
enum AutomationWhenRows {
  typealias Row = SettingsPageViewController.Row
  typealias Option = SettingsPageViewController.Option

  /// Sunday first, cron's day 0.
  static let weekdays = DateFormatter().standaloneWeekdaySymbols ?? []

  static func name(_ cadence: AutomationSchedule.Cadence) -> String {
    switch cadence {
    case .hourly: String(localized: "automations.mobile.hourly", defaultValue: "Hourly")
    case .daily: String(localized: "automations.mobile.daily", defaultValue: "Daily")
    case .weekdays: String(localized: "automations.mobile.weekdays", defaultValue: "Weekdays")
    case .weekly: String(localized: "automations.mobile.weekly", defaultValue: "Weekly")
    case .custom: String(localized: "automations.mobile.customCronOrRRULE", defaultValue: "Custom cron or RRULE")
    }
  }

  static func clock(hour: Int, minute: Int) -> String {
    let formatter = DateFormatter()
    formatter.setLocalizedDateFormatFromTemplate("jmm")
    return Calendar(identifier: .gregorian).date(from: DateComponents(year: 2024, month: 1, day: 1, hour: hour, minute: minute))
      .map(formatter.string) ?? ""
  }

  /// The schedule's words (automation-schedule-label.ts formatAutomationSchedule).
  static func label(_ expression: String) -> String {
    let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return String(localized: "auto.components.automations.automation.schedule.label.086a5a9fe2", defaultValue: "Invalid schedule")
    }
    let schedule = AutomationSchedule(parsing: trimmed)
    let time = clock(hour: schedule.hour, minute: schedule.minute)
    switch schedule.cadence {
    case .custom: return trimmed
    case .hourly:
      let minute = String(format: "%02d", schedule.minute)
      return String(localized: "auto.components.automations.automation.schedule.label.a95afb7483", defaultValue: "Hourly at :\(minute)")
    case .daily:
      return String(localized: "auto.components.automations.automation.schedule.label.280ccd2701", defaultValue: "Daily \(time)")
    case .weekdays:
      return String(localized: "auto.components.automations.automation.schedule.label.3f1422adc1", defaultValue: "Weekdays \(time)")
    case .weekly:
      return String(
        localized: "auto.components.automations.automation.schedule.label.cc71e252ba", defaultValue: "\(weekdays[schedule.day])s \(time)")
    }
  }

  /// Day, Minute or Time under a preset cadence; `change` gets the rule with the new pick.
  static func details(_ schedule: AutomationSchedule, enabled: Bool, change: @escaping (AutomationSchedule) -> Void) -> [Row] {
    func pick(_ edit: (inout AutomationSchedule) -> Void) -> () -> Void {
      var next = schedule
      edit(&next)
      return { [next] in change(next) }
    }
    var rows: [Row] = []
    if schedule.cadence == .weekly {
      rows.append(
        .menu(
          title: String(localized: "automations.mobile.day", defaultValue: "Day"), value: weekdays[schedule.day],
          options: weekdays.indices.map { day in Option(title: weekdays[day], selected: day == schedule.day, action: pick { $0.day = day }) },
          enabled: enabled))
    }
    switch schedule.cadence {
    case .custom: break
    case .hourly:
      let minutes = Set([0, 15, 30, 45, schedule.minute]).sorted()
      func name(_ minute: Int) -> String { String(format: ":%02d", minute) }
      rows.append(
        .menu(
          title: String(localized: "automations.botTarget.minute", defaultValue: "Minute"), value: name(schedule.minute),
          options: minutes.map { minute in
            Option(title: name(minute), selected: minute == schedule.minute, action: pick { $0.minute = minute })
          }, enabled: enabled))
    case .daily, .weekdays, .weekly:
      let now = schedule.hour * 60 + schedule.minute
      let times = Set((0..<48).map { $0 * 30 } + [now]).sorted()
      rows.append(
        .menu(
          title: String(localized: "automations.botTarget.time", defaultValue: "Time"),
          value: clock(hour: schedule.hour, minute: schedule.minute),
          options: times.map { time in
            Option(
              title: clock(hour: time / 60, minute: time % 60), selected: time == now,
              action: pick {
                $0.hour = time / 60
                $0.minute = time % 60
              })
          }, enabled: enabled))
    }
    return rows
  }
}
