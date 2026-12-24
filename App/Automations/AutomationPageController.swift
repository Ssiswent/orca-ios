import OrcaCore
import UIKit

/// What the Automations list, an automation's page, a run's page and Home's tab share: the model they read, the
/// notes above their rows, and the rows themselves.
class AutomationPageController: SettingsActionPageController {
  let model: AutomationsModel

  init(model: AutomationsModel) {
    self.model = model
    super.init()
    hidesBottomBarWhenPushed = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// The page's bar under the thumb; empty hides it.
  var bar: [UIBarButtonItem] = [] {
    didSet {
      toolbarItems = bar
      if view.window != nil { navigationController?.setToolbarHidden(bar.isEmpty, animated: false) }
    }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    navigationController?.setToolbarHidden(bar.isEmpty, animated: animated)
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    navigationController?.setToolbarHidden(true, animated: animated)
  }

  override func updateProperties() {
    super.updateProperties()
    model.follow()
    draw()
  }

  /// Rebuilds the rows; `sections` and `decor` start empty.
  func build(_ sections: inout [Section]) {}

  final func draw() {
    guard isViewLoaded else { return }
    decor = [:]
    var next: [Section] = []
    notes(&next)
    build(&next)
    sections = next
  }

  /// Offline, a computer too old, or what failed (AutomationCatalogNotes).
  private func notes(_ sections: inout [Section]) {
    if !model.connected {
      sections.append(note(String(localized: "automations.mobile.offlineSaved", defaultValue: "Offline. Showing saved automations.")))
    }
    guard let failure = model.failure else { return }
    if AutomationPresentation.isOutdated(failure) {
      sections.append(
        Section(rows: [
          .status(
            icon: .circleArrowUp, color: Palette.textSecondary,
            title: String(localized: "host.updateNotice.title", defaultValue: "Update Orca on \(model.session.name)"),
            detail: String(localized: "automations.mobile.needsNewerOrca", defaultValue: "Needed to run automations here"))
        ]))
    } else {
      sections.append(
        Section(rows: [
          .status(icon: .circleAlert, color: Palette.statusRed, title: AutomationPresentation.failure(failure), detail: nil),
          .button(title: String(localized: "automations.mobile.refresh", defaultValue: "Refresh"), enabled: !model.disabled) {
            [weak self] in self?.model.load(explicit: true)
          },
        ]))
    }
  }

  func note(_ text: String, error: Bool = false) -> Section { Section(footerView: AutomationNoteView(text, error: error), rows: []) }

  /// One of the page's empty, loading or failed states, where the rows would be.
  func state(_ configuration: UIContentUnavailableConfiguration) -> Section {
    let view = UIView()
    let content = UIContentUnavailableView(configuration: configuration)
    content.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(content)
    content.pin(to: view)
    let height = view.heightAnchor.constraint(equalToConstant: 340)
    height.priority = .init(999)
    height.isActive = true
    return Section(footerView: view, rows: [])
  }

  static func empty(_ icon: Lucide?, _ title: String, _ message: String? = nil) -> UIContentUnavailableConfiguration {
    var state = UIContentUnavailableConfiguration.empty()
    state.image = icon?.image(size: 34, strokeWidth: 1.6)
    state.imageProperties.tintColor = Palette.textMuted
    state.text = title
    state.textProperties.font = .systemFont(ofSize: 17, weight: .semibold)
    state.secondaryText = message
    state.secondaryTextProperties.color = Palette.textSecondary
    return state
  }

  static func loading(_ title: String) -> UIContentUnavailableConfiguration {
    var state = UIContentUnavailableConfiguration.loading()
    state.text = title
    return state
  }

  // MARK: Rows

  /// An automation: its name over its schedule and project, and its switch (AutomationList.tsx).
  func automationRow(
    _ automation: Automation, match: AutomationSearchMatch? = nil, enabled: Bool, onToggle: @escaping (Bool) -> Void,
    onOpen: @escaping () -> Void
  ) -> Styled {
    let line = match?.snippet ?? AutomationPresentation.line(automation, project: model.project(automation))
    let toggle = UISwitch()
    toggle.isOn = automation.enabled
    toggle.isEnabled = enabled
    toggle.accessibilityLabel = String(localized: "automations.mobile.runOnSchedule", defaultValue: "Run \(automation.name) on schedule")
    toggle.addAction(UIAction { [weak toggle] _ in onToggle(toggle?.isOn ?? false) }, for: .valueChanged)
    let orphan = automation.orphanIssue != nil && match?.snippet == nil
    let mark = orphan || match?.snippet != nil ? nil : AgentMark.menuImage(for: automation.agentId, size: 12)
    var decor = Decor(lineColor: orphan ? Palette.statusRed : nil, accessory: toggle)
    decor.fill = { cell in
      guard var content = cell.contentConfiguration as? UIListContentConfiguration else { return }
      if let match, !match.name.isEmpty {
        content.attributedText = Self.marked(automation.name, match.name, font: content.textProperties.font)
      }
      let ranges = match?.snippet != nil ? match?.snippetRanges : match?.line
      if mark != nil || ranges?.isEmpty == false {
        let text = Self.marked(line, ranges ?? [], font: content.secondaryTextProperties.font)
        if let mark { text.insert(Self.mark(mark, font: content.secondaryTextProperties.font), at: 0) }
        content.secondaryAttributedText = text
      }
      cell.contentConfiguration = content
      cell.accessibilityLabel = "\(automation.name), \(line)"
    }
    return (.value(title: automation.name, subtitle: line, action: onOpen), decor)
  }

  /// A run; on its automation's own page the status leads, as the name would repeat (AutomationRunRow).
  func runRow(_ run: AutomationRun, ownPage: Bool = false, onOpen: @escaping () -> Void) -> Styled {
    let status = AutomationPresentation.status(run.status)
    let trigger = AutomationPresentation.trigger(
      run, scheduled: String(localized: "automations.mobile.scheduled", defaultValue: "Scheduled"))
    let time = BotRowText.clock(run.startedAt ?? run.scheduledFor)
    let decor = Decor { cell in
      cell.accessibilityLabel = String(localized: "automations.mobile.runSummary", defaultValue: "\(run.title), \(status), \(time)")
    }
    return (
      .value(title: ownPage ? status : run.title, value: time, subtitle: ownPage ? trigger : "\(status) · \(trigger)", action: onOpen), decor
    )
  }

  /// The agent's mark before a line of text.
  static func mark(_ image: UIImage, font: UIFont) -> NSAttributedString {
    let attachment = NSTextAttachment(image: image)
    attachment.bounds = CGRect(x: 0, y: (font.capHeight - image.size.height) / 2, width: image.size.width, height: image.size.height)
    let text = NSMutableAttributedString(attachment: attachment)
    text.append(NSAttributedString(string: " ", attributes: [.font: font]))
    return text
  }

  /// `ranges` count characters; the text around them keeps the cell's colour.
  static func marked(_ text: String, _ ranges: [Range<Int>], font: UIFont) -> NSMutableAttributedString {
    let marked = NSMutableAttributedString(string: text, attributes: [.font: font])
    let bold = UIFont.systemFont(ofSize: font.pointSize, weight: .bold)
    for range in ranges {
      let start = text.index(text.startIndex, offsetBy: range.lowerBound)
      let end = text.index(text.startIndex, offsetBy: range.upperBound)
      marked.addAttribute(.font, value: bold, range: NSRange(start..<end, in: text))
    }
    return marked
  }
}

/// A line of its own between the groups (SettingsNote).
final class AutomationNoteView: UIView {
  init(_ text: String, error: Bool) {
    super.init(frame: .zero)
    let label = TextLabel(text, size: SettingsList.labelSize, color: error ? Palette.statusRed : Palette.textSecondary, lineHeight: 18, lines: 0)
    label.translatesAutoresizingMaskIntoConstraints = false
    addSubview(label)
    let bottom = label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Spacing.xs)
    bottom.priority = .init(999)
    NSLayoutConstraint.activate([
      label.topAnchor.constraint(equalTo: topAnchor, constant: Spacing.sm), bottom,
      label.leadingAnchor.constraint(equalTo: layoutMarginsGuide.leadingAnchor),
      label.trailingAnchor.constraint(equalTo: layoutMarginsGuide.trailingAnchor),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
