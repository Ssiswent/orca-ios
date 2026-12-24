import OrcaCore
import UIKit
import UserNotifications

/// The choices a first pairing leaves open: how sessions open and whether alerts arrive (app/mobile-onboarding.tsx).
/// Each is asked once; Settings changes either later.
final class FirstRunChoicesViewController: UIViewController {
  enum Step {
    case sessionView
    case notifications
  }

  /// The choices still open on this phone. Alerts the system already allowed or refused were answered.
  static func openSteps() async -> [Step] {
    var steps: [Step] = []
    if !PhoneSettings.sessionViewChosen { steps.append(.sessionView) }
    let permission = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    if permission == .notDetermined, PushCenter.Settings.current.enabled { steps.append(.notifications) }
    return steps
  }

  /// Given the page on screen when the choices end, which closes them.
  var onFinish: ((UIViewController) -> Void)?
  private let steps: [Step]
  private let index: Int
  private let primary = UIButton(configuration: .orcaProminent())
  private let secondary = UIButton(configuration: .glass())

  init(steps: [Step], index: Int = 0) {
    self.steps = steps
    self.index = index
    super.init(nibName: nil, bundle: nil)
    isModalInPresentation = true
    navigationItem.hidesBackButton = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
    if steps.count > 1 {
      let progress = TextLabel(
        String(
          format: String(localized: "app.mobileOnboarding.stepProgress", defaultValue: "Step %1$@ of %2$@"),
          String(index + 1), String(steps.count)),
        size: 15, weight: .medium, color: Palette.textSecondary, tabular: true)
      navigationItem.titleView = progress
    }
    let chat = steps[index] == .sessionView
    let icon = LucideView(chat ? .messageSquare : .bellRing, size: 44, strokeWidth: 1.5)
    let title = TextLabel(
      chat
        ? String(localized: "onboarding.onboardingPage.sessionViewTitle", defaultValue: "How should sessions open?")
        : String(localized: "onboarding.onboardingPage.notificationsTitle", defaultValue: "Don’t miss when an agent needs you"),
      size: 26, weight: .bold, lineHeight: 32, alignment: .center, lines: 0)
    title.accessibilityTraits = .header
    let line = TextLabel(
      chat
        ? String(
          localized: "onboarding.onboardingPage.sessionViewLine", defaultValue: "You can change this any time in Settings → Chat.")
        : String(
          localized: "onboarding.onboardingPage.notificationsLine",
          defaultValue:
            "Orca’s push service tells this phone when an agent finishes or needs you while your computer is idle."),
      size: 17, color: Palette.textSecondary, lineHeight: 24, alignment: .center, lines: 0)

    let column = UIStackView(arrangedSubviews: [icon, title, line])
    column.axis = .vertical
    column.alignment = .center
    column.spacing = Spacing.md
    column.setCustomSpacing(Spacing.xl, after: icon)
    column.translatesAutoresizingMaskIntoConstraints = false
    let scroll = UIScrollView()
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(column)
    let actions = UIStackView(arrangedSubviews: [primary, secondary])
    actions.axis = .vertical
    actions.spacing = Spacing.md
    actions.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    view.addSubview(actions)

    primary.configuration?.title =
      chat
      ? String(localized: "onboarding.onboardingPage.useChatUi", defaultValue: "Use chat")
      : String(localized: "onboarding.onboardingPage.enableNotifications", defaultValue: "Enable notifications")
    secondary.configuration?.title =
      chat
      ? String(localized: "onboarding.onboardingPage.keepTerminal", defaultValue: "Keep terminal")
      : String(localized: "onboarding.onboardingPage.notNow", defaultValue: "Not now")
    secondary.configuration?.baseForegroundColor = Palette.textPrimary
    secondary.accessibilityLabel =
      chat
      ? String(localized: "onboarding.onboardingPage.openInTerminal", defaultValue: "Open sessions in the terminal")
      : String(localized: "onboarding.onboardingPage.skipNotifications", defaultValue: "Skip notifications for now")
    primary.addAction(UIAction { [weak self] _ in self?.choose(first: true) }, for: .primaryActionTriggered)
    secondary.addAction(UIAction { [weak self] _ in self?.choose(first: false) }, for: .primaryActionTriggered)

    let guide = view.safeAreaLayoutGuide
    let content = scroll.contentLayoutGuide
    let frame = scroll.frameLayoutGuide
    let centre = column.centerYAnchor.constraint(equalTo: content.centerYAnchor)
    centre.priority = .defaultHigh
    NSLayoutConstraint.activate([
      actions.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: Spacing.lg),
      actions.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -Spacing.lg),
      actions.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -Spacing.lg),
      primary.heightAnchor.constraint(greaterThanOrEqualToConstant: 50),
      secondary.heightAnchor.constraint(greaterThanOrEqualToConstant: 50),
      scroll.topAnchor.constraint(equalTo: guide.topAnchor),
      scroll.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: actions.topAnchor, constant: -Spacing.md),
      content.widthAnchor.constraint(equalTo: frame.widthAnchor),
      content.heightAnchor.constraint(greaterThanOrEqualTo: frame.heightAnchor),
      column.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Spacing.xl),
      column.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Spacing.xl),
      column.topAnchor.constraint(greaterThanOrEqualTo: content.topAnchor, constant: Spacing.lg),
      column.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -Spacing.lg),
      centre,
    ])
  }

  private func choose(first: Bool) {
    primary.isEnabled = false
    secondary.isEnabled = false
    switch steps[index] {
    case .sessionView:
      PhoneSettings.openSessionsInChat = first
      advance()
    case .notifications:
      Task {
        var settings = PushCenter.Settings.current
        settings.enabled = first ? await PushCenter.shared.requestPermissionIfNeeded() : false
        PushCenter.Settings.current = settings
        advance()
      }
    }
  }

  private func advance() {
    guard index + 1 < steps.count else {
      onFinish?(self)
      return
    }
    let next = FirstRunChoicesViewController(steps: steps, index: index + 1)
    next.onFinish = onFinish
    navigationController?.setViewControllers([next], animated: true)
  }
}
