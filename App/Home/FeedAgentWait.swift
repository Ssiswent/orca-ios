import OrcaCore
import UIKit

/// Keeps the room of Feed's agent rows until the first read, as many as the last launch had
/// (home/tabs/feed-preview-layout.ts).
@MainActor
final class FeedAgentWait {
  private static let countKey = "feed.agentRows"
  private let startedAt = Date()
  /// Settles once per launch; a later refresh or reconnect never brings placeholders back.
  private var settled = false
  private var scheduled = false

  /// How many grey rows stand in for agents still being read, given the `shown` ones there already.
  func placeholders(shown: Int, redraw: @escaping () -> Void) -> Int {
    guard !AppModel.shared.sessions.isEmpty else { return 0 }
    guard !settled else {
      if UserDefaults.standard.integer(forKey: Self.countKey) != shown { UserDefaults.standard.set(shown, forKey: Self.countKey) }
      return 0
    }
    let waited = Date().timeIntervalSince(startedAt)
    let reading = AppModel.shared.sessions.values.contains { session in
      switch session.connectionState {
      case .connecting, .handshaking: true
      // Its first try is about to begin.
      case .disconnected: waited < FeedBotStripModel.firstTry
      case .connected: session.isLoading || AgentHome.shared.activity.isLoading
      default: false
      }
    }
    settled = waited > FeedBotStripModel.longestWait || !reading
    guard !settled else { return placeholders(shown: shown, redraw: redraw) }
    if !scheduled {
      scheduled = true
      for delay in [FeedBotStripModel.revealDelay, FeedBotStripModel.longestWait] {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.05, execute: redraw)
      }
    }
    // A quick read never flashes them.
    guard shown == 0, waited > FeedBotStripModel.revealDelay else { return 0 }
    return UserDefaults.standard.integer(forKey: Self.countKey)
  }
}

/// A grey agent row: its dot, title and words.
struct AgentPlaceholderConfiguration: UIContentConfiguration {
  func makeContentView() -> UIView & UIContentView { AgentPlaceholderView(configuration: self) }
  func updated(for state: UIConfigurationState) -> AgentPlaceholderConfiguration { self }
}

private final class AgentPlaceholderView: RowContentView, UIContentView {
  var configuration: UIContentConfiguration

  init(configuration: AgentPlaceholderConfiguration) {
    self.configuration = configuration
    super.init(frame: .zero)
    let dot = UIView()
    let title = UIView()
    let words = UIView()
    for (bar, radius) in [(dot, 6), (title, 6), (words, 5)] as [(UIView, CGFloat)] {
      bar.backgroundColor = .tertiarySystemFill
      bar.layer.cornerRadius = radius
      bar.translatesAutoresizingMaskIntoConstraints = false
      addSubview(bar)
    }
    let bottom = bottomAnchor.constraint(equalTo: topAnchor, constant: 76)
    bottom.priority = .init(999)
    NSLayoutConstraint.activate([
      bottom,
      dot.centerXAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg + 6),
      dot.centerYAnchor.constraint(equalTo: title.centerYAnchor),
      dot.widthAnchor.constraint(equalToConstant: 12), dot.heightAnchor.constraint(equalToConstant: 12),
      title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Spacing.lg + 24),
      title.topAnchor.constraint(equalTo: topAnchor, constant: 13),
      title.heightAnchor.constraint(equalToConstant: 12),
      title.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.5),
      words.leadingAnchor.constraint(equalTo: title.leadingAnchor),
      words.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 12),
      words.heightAnchor.constraint(equalToConstant: 10),
      words.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.35),
    ])
    isAccessibilityElement = false
    accessibilityElementsHidden = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    layer.removeAnimation(forKey: "pulse")
    guard window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
    let pulse = CABasicAnimation(keyPath: "opacity")
    pulse.fromValue = 1
    pulse.toValue = 0.55
    pulse.duration = 0.6
    pulse.autoreverses = true
    pulse.repeatCount = .infinity
    pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    layer.add(pulse, forKey: "pulse")
  }
}
