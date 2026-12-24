import OrcaCore
import UIKit

/// The owner's moves on items, from a row, a selection or the item's page (items/use-bot-item-moves.ts). Each call
/// is one turn for the bot, however many items it names.
@MainActor
struct BotItemMoves {
  let session: HostSession
  weak var presenter: UIViewController?
  /// After a write: whether it landed.
  var onDone: (Bool) -> Void

  // MARK: Menus

  /// Every status, the item's own checked, then Snooze.
  func moveMenu(_ items: [BotItem], title: String = "", image: UIImage? = nil) -> UIMenu {
    let current = items.count == 1 ? items[0].status : nil
    let statuses = BotItemStatusText.choices(session.status).map { status in
      UIAction(title: BotItemStatusText.name(status), image: BotItemStatusText.glyph(status), state: current == status ? .on : .off) { _ in
        if status == .waiting { return askNote(items, text: current == .waiting ? items[0].waitText ?? "" : "") }
        if current != status { move(items, to: status) }
      }
    }
    let open = items.filter(\.status.isOpen)
    return UIMenu(
      title: title, image: image,
      children: [UIMenu(options: .displayInline, children: statuses)]
        + (open.isEmpty ? [] : [UIMenu(options: .displayInline, children: [snoozeMenu(open)])]))
  }

  /// Built as it opens, so its times are never behind the clock.
  func snoozeMenu(_ items: [BotItem]) -> UIMenu {
    UIMenu(
      title: String(localized: "bots.items.snooze.sheet", defaultValue: "Snooze…"), image: Lucide.alarmClock.image(size: 18),
      children: [UIDeferredMenuElement.uncached { $0(snoozeActions(items)) }])
  }

  func snoozeActions(_ items: [BotItem]) -> [UIMenuElement] {
    let now = Date()
    let presets = BotItemSnooze.presets(now: now).map { preset, at in
      let title = switch preset {
      case .later(let hours?): String(localized: "bots.items.snooze.inHours", defaultValue: "In \(hours) hours")
      case .later: String(localized: "bots.items.snooze.later", defaultValue: "Later today")
      case .tomorrow: String(localized: "bots.items.snooze.tomorrow", defaultValue: "Tomorrow")
      case .monday: String(localized: "bots.items.snooze.monday", defaultValue: "Monday")
      }
      return UIAction(title: title, subtitle: BotItemStatusText.snoozeTime(at.timeIntervalSince1970 * 1000)) { _ in
        snooze(items, until: at)
      }
    }
    let days = BotItemSnooze.days(now: now).map { day in
      UIMenu(
        title: Self.day(day),
        children: BotItemSnooze.hours(on: day, now: now).map { hour in
          UIAction(title: hour.formatted(date: .omitted, time: .shortened)) { _ in snooze(items, until: hour) }
        })
    }
    let pick = UIMenu(
      title: String(localized: "bots.items.snooze.pick", defaultValue: "Pick a time…"), image: Lucide.calendarClock.image(size: 18),
      children: days)
    let snoozed = items.contains { $0.isSnoozed(now: now.timeIntervalSince1970 * 1000) }
    let end = UIAction(
      title: String(localized: "bots.items.snooze.unsnooze", defaultValue: "Unsnooze"), image: Lucide.alarmClockOff.image(size: 18)
    ) { _ in snooze(items, until: nil) }
    return presets + [pick] + (snoozed ? [UIMenu(options: .displayInline, children: [end])] : [])
  }

  private static func day(_ date: Date) -> String {
    if Calendar.current.isDateInToday(date) { return String(localized: "bots.items.snooze.today", defaultValue: "Today") }
    if Calendar.current.isDateInTomorrow(date) {
      return String(localized: "bots.items.snooze.tomorrow", defaultValue: "Tomorrow")
    }
    return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
  }

  // MARK: Writes

  func move(_ items: [BotItem], to status: BotItem.Status, note: String? = nil) {
    Task {
      do throws(BotItemWriteFailure) {
        try await session.api.setBotItems(items.map(\.uid), status: status, note: note, host: session.status)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        Toast.shared.show(Self.moved(items, to: status))
        onDone(true)
      } catch {
        Toast.shared.show(failed(items, to: status, error), kind: .error)
        onDone(false)
        // What was typed is kept for another try.
        if status == .waiting, let note { askNote(items, text: note) }
      }
    }
  }

  func snooze(_ items: [BotItem], until: Date?) {
    let at = until.map { $0.timeIntervalSince1970 * 1000 }
    Task {
      do throws(BotItemWriteFailure) {
        try await session.api.snoozeBotItems(items, until: at)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        Toast.shared.show(Self.snoozed(items, until: at))
        onDone(true)
      } catch {
        let why = why(error)
        Toast.shared.show(
          online ? String(localized: "bots.items.toast.snoozeFailed", defaultValue: "Couldn’t snooze: \(why)") : why, kind: .error)
        onDone(false)
      }
    }
  }

  /// Waiting takes what the item waits on.
  private func askNote(_ items: [BotItem], text: String) {
    let alert = UIAlertController(
      title: String(localized: "bots.items.wait.placeholder", defaultValue: "Waiting on"),
      message: items.count == 1 ? items[0].title : String(localized: "bots.items.wait.count", defaultValue: "\(items.count) items"),
      preferredStyle: .alert)
    let save = UIAlertAction(title: String(localized: "common.save", defaultValue: "Save"), style: .default) { [weak alert] _ in
      let note = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      move(items, to: .waiting, note: String(note.prefix(200)))
    }
    save.isEnabled = !text.isEmpty
    alert.addTextField { field in
      field.text = text
      field.placeholder = String(localized: "bots.items.wait.placeholder", defaultValue: "Waiting on")
      field.autocapitalizationType = .sentences
      field.addAction(
        UIAction { [weak field] _ in
          save.isEnabled = !(field?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }, for: .editingChanged)
    }
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    alert.addAction(save)
    alert.preferredAction = save
    presenter?.present(alert, animated: true)
  }

  // MARK: Words

  private var online: Bool { session.connectionState == .connected }

  func why(_ failure: BotItemWriteFailure) -> String {
    switch failure {
    case .refused(_, let message) where !message.isEmpty: message
    case .refused: String(localized: "bots.errors.generic", defaultValue: "Something went wrong. Try again.")
    case .unknown:
      String(
        localized: "bots.items.write.unknown",
        defaultValue:
          "The connection dropped while sending, so it may have arrived. Check Activity after it reconnects before sending again.")
    case .notSent: String(localized: "bots.items.write.offline", defaultValue: "\(session.name) is offline.")
    }
  }

  private func failed(_ items: [BotItem], to status: BotItem.Status, _ failure: BotItemWriteFailure) -> String {
    let why = why(failure)
    guard case .refused = failure else { return why }
    guard items.count > 1 else {
      return status == .done
        ? String(localized: "bots.items.toast.doneFailed", defaultValue: "Couldn’t mark it done: \(why)")
        : String(localized: "orcaios.bots.items.moveFailedOne", defaultValue: "Couldn’t move it: \(why)")
    }
    return String(localized: "bots.items.toast.moveFailed", defaultValue: "Couldn’t move \(items.count) items: \(why)")
  }

  private static func moved(_ items: [BotItem], to status: BotItem.Status) -> String {
    let name = BotItemStatusText.name(status)
    guard items.count == 1, let only = items.first else {
      return String(localized: "bots.items.toast.movedMany", defaultValue: "Moved \(items.count) items to \(name)")
    }
    switch status {
    case .done: return String(localized: "bots.items.toast.markedDone", defaultValue: "Marked \(only.title) done")
    case .canceled: return String(localized: "bots.items.toast.canceledOne", defaultValue: "Canceled \(only.title)")
    default: return String(localized: "bots.items.toast.movedOne", defaultValue: "Moved \(only.title) to \(name)")
    }
  }

  private static func snoozed(_ items: [BotItem], until: Double?) -> String {
    let only = items.count == 1 ? items.first : nil
    guard let when = until.map(BotItemStatusText.snoozeTime) else {
      return only.map { String(localized: "bots.items.toast.unsnoozedOne", defaultValue: "Unsnoozed \($0.title)") }
        ?? String(localized: "bots.items.toast.unsnoozedMany", defaultValue: "Unsnoozed \(items.count) items")
    }
    return only.map { String(localized: "bots.items.toast.snoozedOne", defaultValue: "Snoozed \($0.title) until \(when)") }
      ?? String(localized: "bots.items.toast.snoozedMany", defaultValue: "Snoozed \(items.count) items until \(when)")
  }
}
