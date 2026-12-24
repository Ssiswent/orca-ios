import OrcaCore
import UIKit

/// What one line of the transcript stands for, to read and to copy: an answered prompt, a subagent's answer,
/// a message between agents (MobileNativeChatEventSheet.tsx). What is still changing is read again as it does.
final class ChatDetailSheet: UIViewController {
  enum Part: Equatable {
    case heading(String)
    case prose(String)
    case plain(String, muted: Bool = false)
    case code(String)
    case facts(String)
    case link(String, id: String)
    case images([String])
    case spinner
  }

  struct Page: Equatable {
    var title: String
    var subtitle: String?
    var parts: [Part]
    /// The button that copies, and what it copies.
    var copyTitle: String?
    var copyText: String?
    /// The filled button at the end, such as "Open chat".
    var action: String?
  }

  struct Links {
    var openFile: ((String) -> Void)?
    var files: ChatFileLinks?
    var openURL: ((URL) -> Void)?
    /// A link part's id, or nil for the filled button.
    var follow: ((String?) -> Void)?
    var images: (([String]) -> [ImageViewerController.Source])?
    var openImage: ((String) -> Void)?
  }

  private let page: () -> Page
  private let links: Links
  private let stack = UIStackView()
  private var shown: Page?

  init(links: Links, page: @escaping () -> Page) {
    self.links = links
    self.page = page
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func inSheet() -> UIViewController {
    let navigation = UINavigationController(rootViewController: self)
    if let sheet = navigation.sheetPresentationController {
      sheet.detents = [.medium(), .large()]
      sheet.prefersGrabberVisible = true
    }
    return navigation
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    let scroll = UIScrollView()
    scroll.alwaysBounceVertical = true
    scroll.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    scroll.pin(to: view)
    stack.axis = .vertical
    stack.spacing = Spacing.sm
    stack.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: Spacing.md),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -Spacing.xl),
      stack.leadingAnchor.constraint(equalTo: scroll.safeAreaLayoutGuide.leadingAnchor, constant: Spacing.lg),
      stack.trailingAnchor.constraint(equalTo: scroll.safeAreaLayoutGuide.trailingAnchor, constant: -Spacing.lg),
    ])
  }

  override func updateProperties() {
    super.updateProperties()
    let next = page()
    guard next != shown else { return }
    draw(next, changed: shown)
    shown = next
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    navigationController?.setToolbarHidden(toolbarItems?.isEmpty ?? true, animated: false)
  }

  private func draw(_ page: Page, changed old: Page?) {
    title = page.title
    navigationItem.subtitle = page.subtitle
    if old?.parts != page.parts {
      stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
      for (index, part) in page.parts.enumerated() { stack.addArrangedSubview(view(part, index)) }
      for case (.heading, let view) in zip(page.parts.dropFirst(), stack.arrangedSubviews) { stack.setCustomSpacing(Spacing.lg, after: view) }
    }
    var items: [UIBarButtonItem] = []
    if let title = page.copyTitle, page.copyText?.isEmpty == false {
      items.append(CopyBarButton(title: title) { [weak self] in self?.shown?.copyText ?? "" })
    }
    if let title = page.action {
      let button = UIBarButtonItem(title: title, primaryAction: UIAction { [weak self] _ in self?.leave { $0.follow?(nil) } })
      button.style = .prominent
      items.append(button)
    }
    toolbarItems = items.flatMap { [UIBarButtonItem.flexibleSpace(), $0] } + (items.isEmpty ? [] : [.flexibleSpace()])
    navigationController?.setToolbarHidden(items.isEmpty, animated: false)
  }

  private func leave(_ open: @escaping (Links) -> Void) {
    let links = links
    dismiss(animated: true) { open(links) }
  }

  private func view(_ part: Part, _ index: Int) -> UIView {
    switch part {
    case .heading(let text):
      let label = TextLabel(text, size: 13, color: Palette.textMuted, lines: 0)
      label.accessibilityTraits.insert(.header)
      return label
    case .plain(let text, let muted):
      return selectable(text, font: .systemFont(ofSize: Typography.bodySize), color: muted ? Palette.textMuted : Palette.textPrimary)
    case .facts(let text): return selectable(text, font: .systemFont(ofSize: 13), color: Palette.textMuted)
    case .code(let text):
      let view = selectable(text, font: Typography.mono(12), color: Palette.textPrimary)
      view.backgroundColor = Palette.bgRaised
      view.textContainerInset = .init(top: 10, left: 12, bottom: 10, right: 12)
      view.layer.cornerRadius = Radius.surface
      view.layer.cornerCurve = .continuous
      return view
    case .prose(let text):
      let prose = ChatAnswerMarkdownView()
      prose.links = links.files
      prose.onOpenURL = { [weak self] url in self?.leave { $0.openURL?(url) } }
      prose.onOpenPath = { [weak self] path in self?.leave { $0.openFile?(path) } }
      let holder = ProseHolder(prose)
      prose.show(text, streaming: false, identity: "\(index)-\(text.hashValue)")
      prose.onHeightChange = { [weak holder] in holder?.invalidateIntrinsicContentSize() }
      return holder
    case .link(let title, let id):
      var configuration = UIButton.Configuration.plain()
      configuration.title = title
      configuration.image = Lucide.arrowUpRight.image(size: 14)
      configuration.imagePlacement = .trailing
      configuration.imagePadding = 4
      configuration.baseForegroundColor = Palette.accentBlue
      configuration.contentInsets = .init(top: 8, leading: 0, bottom: 8, trailing: 0)
      let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.leave { $0.follow?(id) } })
      button.contentHorizontalAlignment = .leading
      return button
    case .images(let paths):
      let thumbs = ChatImageStack()
      thumbs.show(links.images?(paths) ?? [])
      thumbs.onOpen = { [weak self] index in
        guard paths.indices.contains(index) else { return }
        self?.leave { $0.openImage?(paths[index]) }
      }
      return thumbs
    case .spinner:
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      return spinner
    }
  }

  private func selectable(_ text: String, font: UIFont, color: UIColor) -> UITextView {
    let view = UITextView()
    view.isEditable = false
    view.isScrollEnabled = false
    view.backgroundColor = .clear
    view.textContainer.lineFragmentPadding = 0
    view.textContainerInset = .zero
    view.font = font
    view.textColor = color
    view.text = text
    return view
  }
}
