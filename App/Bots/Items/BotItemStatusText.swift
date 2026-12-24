import OrcaCore
import UIKit

/// Item statuses in words and glyphs, as the official status icon draws them.
enum BotItemStatusText {
  static func name(_ status: BotItem.Status) -> String {
    switch status {
    case .planned: String(localized: "bots.items.status.planned", defaultValue: "Planned")
    case .working: String(localized: "bots.items.status.working", defaultValue: "In progress")
    case .waiting: String(localized: "bots.items.status.waiting", defaultValue: "Waiting")
    case .needsYou: String(localized: "bots.items.status.needsYou", defaultValue: "Needs you")
    case .done: String(localized: "bots.items.status.done", defaultValue: "Done")
    case .canceled: String(localized: "bots.items.status.canceled", defaultValue: "Canceled")
    }
  }

  /// The statuses the picker lists; Waiting only on a desktop that takes it.
  static func choices(_ status: HostStatus?) -> [BotItem.Status] {
    BotItem.Status.allCases.filter { $0 != .waiting || status?.supports(HostCapability.botItemWaiting) == true }
  }

  /// "6:00 PM" today, "Thu 9:00 AM" within six days, else "Nov 30, 9:00 AM".
  static func snoozeTime(_ milliseconds: Double) -> String {
    let date = Date(timeIntervalSince1970: milliseconds / 1000)
    let calendar = Calendar.current
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()), to: calendar.startOfDay(for: date)).day ?? 0
    if days == 0 { return date.formatted(date: .omitted, time: .shortened) }
    if (1...6).contains(days) { return date.formatted(.dateTime.weekday(.abbreviated).hour().minute()) }
    return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
  }

  /// The chat an item belongs to, as its page and menus name it.
  static func chat(_ item: BotItem) -> String {
    if item.chatKind == "home" || item.chatGone { return String(localized: "bots.items.homeChat", defaultValue: "Home Chat") }
    return item.chatTitle ?? String(localized: "bots.items.chatFallback", defaultValue: "Chat")
  }

  /// What a Needs you item asks: its first question, with how many when it asks several, else its words.
  static func question(_ item: BotItem) -> String? {
    guard let question = item.question else { return nil }
    let (line, count) = question.line
    if count > 1 {
      return line.isEmpty
        ? String(localized: "bots.needs.questions", defaultValue: "\(count) questions")
        : String(localized: "bots.needs.questionWithCount", defaultValue: "\(line) · \(count) questions")
    }
    if !line.isEmpty { return line }
    return question.images.isEmpty ? nil : String(localized: "chat.nativeChatProse.attachedImage", defaultValue: "Attached image")
  }

  /// The status glyph: a filled dot for Needs you, an amber ring for In progress, a half-filled circle for
  /// Waiting, a dashed circle for Planned, a green check for Done and a slashed circle for Canceled.
  static func glyph(_ status: BotItem.Status, faded: Bool = false, size: CGFloat = 12) -> UIImage {
    switch status {
    case .done:
      return Lucide.circleCheck.image(size: size + 2).withTintColor(Palette.statusGreen, renderingMode: .alwaysOriginal)
    case .canceled:
      return Lucide.circleSlash.image(size: size + 2).withTintColor(Palette.textMuted, renderingMode: .alwaysOriginal)
    default: break
    }
    let traits = UITraitCollection.current
    let image = UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { context in
      let cg = context.cgContext
      let rect = CGRect(x: 0, y: 0, width: size, height: size)
      switch status {
      case .needsYou:
        cg.setFillColor((faded ? Palette.textMuted : Palette.agentQuestion).resolvedColor(with: traits).cgColor)
        cg.fillEllipse(in: rect)
      case .working:
        cg.setStrokeColor(Palette.statusAmber.resolvedColor(with: traits).cgColor)
        cg.setLineWidth(2)
        cg.strokeEllipse(in: rect.insetBy(dx: 1, dy: 1))
      case .waiting:
        let color = Palette.textMuted.resolvedColor(with: traits).cgColor
        cg.setStrokeColor(color)
        cg.setLineWidth(1.5)
        cg.strokeEllipse(in: rect.insetBy(dx: 0.75, dy: 0.75))
        cg.setFillColor(color)
        cg.addArc(
          center: CGPoint(x: size / 2, y: size / 2), radius: size / 2 - 2.5, startAngle: 0, endAngle: .pi,
          clockwise: false)
        cg.fillPath()
      default:
        cg.setStrokeColor(Palette.textMuted.resolvedColor(with: traits).cgColor)
        cg.setLineWidth(1.5)
        cg.setLineDash(phase: 0, lengths: [2, 2])
        cg.strokeEllipse(in: rect.insetBy(dx: 0.75, dy: 0.75))
      }
    }
    return image.withRenderingMode(.alwaysOriginal)
  }
}
