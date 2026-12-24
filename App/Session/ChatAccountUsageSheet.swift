import OrcaCore
import UIKit

/// `/usage`: the account this chat runs on and what is left of its limits. Each opening reads afresh.
final class ChatAccountUsageSheet: UIViewController {
  private let read: () async -> ChatAccountUsage
  private let provider: String
  private let column = UIStackView()

  init(provider: String, read: @escaping () async -> ChatAccountUsage) {
    self.provider = provider
    self.read = read
    super.init(nibName: nil, bundle: nil)
    sheetPresentationController?.detents = [.medium(), .large()]
    sheetPresentationController?.prefersGrabberVisible = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .clear
    let scroll = UIScrollView()
    view.addSubview(scroll)
    scroll.pin(to: view)
    column.axis = .vertical
    column.spacing = Spacing.md
    column.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(column)
    NSLayoutConstraint.activate([
      column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: Spacing.xl),
      column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -Spacing.xl),
      column.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: Spacing.xl),
      column.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -Spacing.xl),
    ])
    load()
  }

  private func load() {
    let spinner = UIActivityIndicatorView(style: .medium)
    spinner.startAnimating()
    let loading = TextLabel(
      String(format: String(localized: "components.native-chat.usage.loading", defaultValue: "Loading %1$@ usage…"), provider),
      size: Typography.bodySize, color: Palette.textMuted)
    spinner.keepWidth()
    let row = UIStackView(arrangedSubviews: [spinner, loading, UIView()])
    row.spacing = Spacing.sm
    draw([row])
    Task { [weak self] in
      guard let read = self?.read else { return }
      let usage = await read()
      self?.show(usage)
    }
  }

  private func show(_ usage: ChatAccountUsage) {
    switch usage {
    case .ok(let account, let limits):
      let name = TextLabel(Self.name(account, provider: limits.provider), size: Typography.bodySize, weight: .medium, lines: 2)
      var rows: [UIView] = [
        TextLabel(
          String(localized: "components.native-chat.usage.account", defaultValue: "Account used by this chat"), size: 13,
          color: Palette.textMuted), name,
      ]
      if let bars = UsageWindowsView.make(usage: limits, fetching: nil, showsEmpty: false, now: Date().timeIntervalSince1970 * 1000) {
        rows.append(bars)
      }
      if let error = limits.error, !error.isEmpty {
        rows.append(TextLabel(error, size: 13, color: Palette.textSecondary, lines: 0))
      } else if !limits.hasUsageData {
        rows.append(
          TextLabel(
            limits.metadata.isPayPerUse
              ? String(localized: "components.native-chat.usage.payPerUse", defaultValue: "Pay per use")
              : String(localized: "components.native-chat.usage.noQuota", defaultValue: "Quota isn't available for this account."),
            size: Typography.bodySize, color: Palette.textSecondary, lines: 0))
      }
      if limits.status == "error" { rows.append(retry()) }
      draw(rows)
    case .unsupported(let reason):
      let words = reason == "codexVersion"
        ? String(
          localized: "components.native-chat.usage.codexVersion", defaultValue: "This Codex version doesn’t report usage. Update Codex.")
        : String(
          localized: "components.native-chat.usage.apiKeyAuth",
          defaultValue: "Codex usage isn’t available with an API key. Sign in to Codex with a ChatGPT account to view usage.")
      draw([TextLabel(words, size: Typography.bodySize, color: Palette.textSecondary, lines: 0)])
    case .failed:
      let words = String(
        format: String(localized: "components.native-chat.usage.failed", defaultValue: "%1$@ usage couldn't be loaded."), provider)
      draw([TextLabel(words, size: Typography.bodySize, color: Palette.textSecondary, lines: 0), retry()])
    }
  }

  private func draw(_ rows: [UIView]) {
    column.arrangedSubviews.forEach { $0.removeFromSuperview() }
    let title = TextLabel(
      String(format: String(localized: "components.native-chat.usage.title", defaultValue: "%1$@ usage"), provider), size: 17,
      weight: .semibold)
    ([title] + rows).forEach(column.addArrangedSubview)
    column.setCustomSpacing(Spacing.lg, after: title)
  }

  private func retry() -> UIView {
    var configuration = UIButton.Configuration.glass()
    configuration.title = String(localized: "components.native-chat.usage.retry", defaultValue: "Try again")
    let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.load() })
    button.heightAnchor.constraint(equalToConstant: 44).isActive = true
    return button
  }

  private static func name(_ account: ChatAccountUsage.Account, provider: String) -> String {
    switch account {
    case .named(let name): return name
    case .system(let email):
      let system = String(localized: "auto.components.status.bar.StatusBar.c676918adc", defaultValue: "System default")
      return email.map { "\(system) · \($0)" } ?? system
    case .managed:
      return switch provider {
      case "antigravity": String(localized: "components.native-chat.usage.googleAccount", defaultValue: "Saved Google account")
      case "claude": String(localized: "components.native-chat.usage.claudeAccount", defaultValue: "Claude account")
      default: String(localized: "auto.lib.codex.session.restart.9f0b1c2d3e", defaultValue: "Codex account")
      }
    case .shared: return String(localized: "components.native-chat.usage.sharedAccount", defaultValue: "Current shared account")
    case .signedOut: return String(localized: "components.native-chat.usage.signedOut", defaultValue: "Not signed in")
    case .unknown: return String(localized: "components.native-chat.usage.unknown", defaultValue: "Account unavailable")
    case .apiKey: return String(localized: "components.native-chat.usage.customAuth", defaultValue: "API key or custom endpoint")
    case .geminiKey: return String(localized: "components.native-chat.usage.geminiKey", defaultValue: "Gemini API key")
    case .googlePlatform: return "Google Agent Platform"
    case .geminiEnterprise(let name): return name.map { "Gemini Enterprise · \($0)" } ?? "Gemini Enterprise"
    }
  }
}
