import OrcaCore
import UIKit

/// What a teammate shares, before it is accepted (InviteSheetContent in MobileSharedAgentRequestRows.tsx).
final class SharedAgentInviteViewController: UIViewController {
  private let request: SharedAgentRequest
  private let onAnswer: (Bool) -> Void

  private init(request: SharedAgentRequest, onAnswer: @escaping (Bool) -> Void) {
    self.request = request
    self.onAnswer = onAnswer
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  static func sheet(_ request: SharedAgentRequest, onAnswer: @escaping (Bool) -> Void) -> UIViewController {
    let page = SharedAgentInviteViewController(request: request, onAnswer: onAnswer)
    page.sheetPresentationController?.detents = [.medium(), .large()]
    page.sheetPresentationController?.prefersGrabberVisible = true
    return page
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgPanel
    let avatar = BotAvatarView(size: 56, circular: true)
    avatar.show(request.face)
    let title = TextLabel(size: 20, weight: .semibold, alignment: .center, lines: 2)
    title.text = request.botName
    title.accessibilityTraits = .header
    let by = TextLabel(size: 14, color: Palette.textSecondary, alignment: .center, lines: 0)
    by.text = String(localized: "bots.share.invite.sharedWithYou", defaultValue: "\(request.ownerName) shared it with you")
    let column = UIStackView(arrangedSubviews: [avatar, title, by])
    column.axis = .vertical
    column.alignment = .center
    column.spacing = Spacing.sm
    column.setCustomSpacing(Spacing.xs, after: title)
    if let purpose = request.purpose {
      let label = TextLabel(size: 14, color: Palette.textSecondary, alignment: .center, lines: 4)
      label.text = purpose
      column.addArrangedSubview(label)
    }
    let facts = facts
    column.setCustomSpacing(Spacing.lg, after: column.arrangedSubviews.last!)
    column.addArrangedSubview(facts)
    facts.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
    if !request.services.isEmpty {
      column.setCustomSpacing(Spacing.lg, after: facts)
      column.addArrangedSubview(uses)
    }

    let scroll = UIScrollView()
    scroll.alwaysBounceVertical = false
    scroll.translatesAutoresizingMaskIntoConstraints = false
    column.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(column)
    let buttons = UIStackView(arrangedSubviews: [
      button(String(localized: "bots.share.decline", defaultValue: "Decline"), .glass(), accept: false),
      button(String(localized: "bots.share.accept", defaultValue: "Accept"), .prominentGlass(), accept: true),
    ])
    buttons.spacing = Spacing.md
    buttons.distribution = .fillEqually
    buttons.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    view.addSubview(buttons)
    let margins = view.layoutMarginsGuide
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: view.topAnchor), scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -Spacing.md),
      column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: Spacing.xl + Spacing.sm),
      column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -Spacing.md),
      column.leadingAnchor.constraint(equalTo: margins.leadingAnchor), column.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
      scroll.contentLayoutGuide.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
      buttons.leadingAnchor.constraint(equalTo: margins.leadingAnchor), buttons.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
      buttons.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -Spacing.md),
    ])
  }

  private func button(_ title: String, _ configuration: UIButton.Configuration, accept: Bool) -> UIButton {
    var configuration = configuration
    configuration.title = title
    configuration.buttonSize = .large
    if accept { configuration.baseBackgroundColor = Palette.createActionFill }
    return UIButton(
      configuration: configuration,
      primaryAction: UIAction { [weak self] _ in
        guard let self else { return }
        dismiss(animated: true)
        onAnswer(accept)
      })
  }

  /// What accepting means.
  private var facts: UIView {
    let owner = request.ownerShortName
    let lines: [(Lucide, String)] = [
      (
        .laptop,
        String(
          localized: "bots.share.invite.ownWorkspace",
          defaultValue: "You get your own chats, terminals and browser tabs on \(owner)’s computer, using \(owner)’s accounts.")
      ),
      (
        .eye,
        String(
          localized: "bots.share.invite.everyoneSeesChats",
          defaultValue: "Everyone with access sees all of \(request.botName)’s chats.")
      ),
      (.moon, String(localized: "bots.share.invite.pausesThere", defaultValue: "It pauses while that computer is off.")),
    ]
    let rows = lines.map { icon, words in
      let label = TextLabel(size: 15, lines: 0)
      label.text = words
      let image = LucideView(icon, size: 17, strokeWidth: 2, color: Palette.textSecondary)
      image.setContentHuggingPriority(.required, for: .horizontal)
      image.setContentCompressionResistancePriority(.required, for: .horizontal)
      let row = UIStackView(arrangedSubviews: [image, label])
      row.spacing = Spacing.md
      row.alignment = .top
      return row
    }
    let group = UIStackView(arrangedSubviews: rows)
    group.axis = .vertical
    group.spacing = Spacing.md
    group.isLayoutMarginsRelativeArrangement = true
    group.directionalLayoutMargins = .init(top: Spacing.lg, leading: Spacing.lg, bottom: Spacing.lg, trailing: Spacing.lg)
    group.backgroundColor = Palette.bgRaised
    group.layer.cornerRadius = 20
    group.layer.cornerCurve = .continuous
    return group
  }

  private var uses: UIView {
    let label = TextLabel(size: 13, color: Palette.textSecondary)
    label.text = String(localized: "bots.share.invite.uses", defaultValue: "Uses")
    let row = UIStackView(arrangedSubviews: [label])
    row.spacing = Spacing.md
    row.alignment = .center
    for service in request.services {
      let name = switch service {
      case .github: "GitHub"
      case .slack: "Slack"
      case .linear: "Linear"
      case .google: "Google"
      }
      let mark = UIImageView(image: ConnectorMark.logo(service.rawValue, size: 14))
      mark.tintColor = Palette.textPrimary
      let words = TextLabel(size: 13)
      words.text = name
      let chip = UIStackView(arrangedSubviews: [mark, words])
      chip.spacing = 5
      chip.alignment = .center
      row.addArrangedSubview(chip)
    }
    return row
  }
}
