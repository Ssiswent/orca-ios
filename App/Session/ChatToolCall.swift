import OrcaCore
import UIKit

/// A call's whole output on its own page: read again from the host when the transcript only carried its
/// head (agentSession.item), monospaced and selectable.
final class ToolOutputViewController: UIViewController {
  private let call: TranscriptItem.ToolCall
  private let load: (() async -> TranscriptItem.ToolCall?)?
  /// Load even when the call isn't cut short: the call shown is a stand-in until the real one is found.
  private let alwaysLoad: Bool
  private let live: (() -> TranscriptItem.ToolCall)?
  private let text = UITextView()
  private let spinner = UIActivityIndicatorView(style: .medium)
  private var displayed: TranscriptItem.ToolCall?
  private var loaded: TranscriptItem.ToolCall?
  private var startedLoading = false

  init(
    call: TranscriptItem.ToolCall, load: (() async -> TranscriptItem.ToolCall?)?, alwaysLoad: Bool = false,
    live: (() -> TranscriptItem.ToolCall)? = nil
  ) {
    self.call = call
    self.load = load
    self.alwaysLoad = alwaysLoad
    self.live = live
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  static func sheet(
    call: TranscriptItem.ToolCall, load: (() async -> TranscriptItem.ToolCall?)?, alwaysLoad: Bool = false,
    live: (() -> TranscriptItem.ToolCall)? = nil
  ) -> UIViewController {
    let navigation = UINavigationController(
      rootViewController: ToolOutputViewController(call: call, load: load, alwaysLoad: alwaysLoad, live: live))
    if let sheet = navigation.sheetPresentationController {
      sheet.detents = [.large()]
      sheet.prefersGrabberVisible = true
    }
    return navigation
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    // A terminal's page: its colours, whatever the app's appearance.
    view.backgroundColor = TerminalText.background
    overrideUserInterfaceStyle = .dark
    navigationController?.overrideUserInterfaceStyle = .dark
    navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
      self?.dismiss(animated: true)
    })
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      image: Lucide.copy.image(size: 20), primaryAction: UIAction { [weak self] _ in
        UIPasteboard.general.string = self?.text.text
        UINotificationFeedbackGenerator().notificationOccurred(.success)
      })
    navigationItem.leftBarButtonItem?.accessibilityLabel = String(localized: "common.copy", defaultValue: "Copy")
    text.isEditable = false
    text.backgroundColor = .clear
    text.font = Typography.mono(12)
    text.textColor = Palette.textPrimary
    text.textContainerInset = UIEdgeInsets(top: Spacing.md, left: Spacing.md, bottom: Spacing.xl, right: Spacing.md)
    text.alwaysBounceVertical = true
    text.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(text)
    text.pin(to: view)
    spinner.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(spinner)
    NSLayoutConstraint.activate([
      spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      spinner.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Spacing.xl),
    ])
    refresh(call)
  }

  override func updateProperties() {
    super.updateProperties()
    if let live { refresh(live()) }
  }

  private func refresh(_ call: TranscriptItem.ToolCall) {
    show(loaded ?? call)
    guard !startedLoading, call.outputTruncated || (alwaysLoad && live == nil), let load else { return }
    startedLoading = true
    spinner.startAnimating()
    Task { [weak self] in
      let full = await load()
      guard let self else { return }
      self.spinner.stopAnimating()
      if let full {
        self.loaded = full
        self.show(full)
      } else if !self.alwaysLoad {
        let alert = UIAlertController(
          title: String(localized: "session.nativeChatFullContent.loadOutputFailed", defaultValue: "Retry full output"),
          message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "common.ok", defaultValue: "OK"), style: .default))
        self.present(alert, animated: true)
      }
    }
  }

  private func show(_ call: TranscriptItem.ToolCall) {
    guard call != displayed else { return }
    displayed = call
    title = call.name
    navigationItem.subtitle = call.summary.replacingOccurrences(of: "\n", with: " ")
    let offset = text.contentOffset
    let wasAtBottom = offset.y > 0 && offset.y + text.bounds.height >= text.contentSize.height - 24
    let input = Self.inputText(call)
    text.attributedText = TerminalText.render(command: input, output: call.output ?? "")
    if live != nil {
      if wasAtBottom { text.scrollRangeToVisible(NSRange(location: text.attributedText.length, length: 0)) }
      else { text.setContentOffset(offset, animated: false) }
    }
  }

  /// What the call was given: a command as typed, a subagent's task and instructions, or each argument.
  private static func inputText(_ call: TranscriptItem.ToolCall) -> String {
    if let command = call.input["command"]?.stringValue { return command }
    if let prompt = call.input["prompt"]?.stringValue {
      return [call.input["description"]?.stringValue, prompt].compactMap { $0 }.filter { !$0.isEmpty }
        .joined(separator: "\n\n")
    }
    if case .object(let fields) = call.input {
      return fields.keys.sorted().map { key in
        let value = fields[key]!
        return "\(key): \(value.stringValue ?? value.serialized())"
      }.joined(separator: "\n")
    }
    return call.input.stringValue ?? ""
  }
}
