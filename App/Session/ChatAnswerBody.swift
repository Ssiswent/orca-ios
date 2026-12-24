import Litext
import MarkdownView
import OrcaCore
import UIKit

/// What an answer's pictures, pages and cards need from the chat around them.
@MainActor
final class AnswerServices {
  var images: ChatImageLoader?
  var visuals: ChatVisualLoader?
  var links: ChatFileLinks?
  /// Opens a picture by its source, among all the chat's.
  var openImage: ((String) -> Void)?
  var present: ((UIViewController) -> Void)?
  /// The card a `::orca-webhook` line stands for; without one the line draws nothing.
  var webhookCard: ((String) -> UIView & AnswerBlock)?

  /// Web pictures the reader asked to load, until the app closes.
  static var approved: Set<String> = []
}

/// One part of an answer that knows its height at a width before it is laid out.
@MainActor
protocol AnswerBlock: UIView {
  func height(width: CGFloat) -> CGFloat
}

/// An answer's words with what stands between them: pages, pictures, diagrams, callouts, folded sections.
final class AnswerBodyView: UIView {
  var onOpenURL: ((URL) -> Void)?
  var onOpenPath: ((String) -> Void)?
  /// Set after the first words are drawn too: the parts already here learn of it.
  var onQuote: ((String) -> Void)? {
    didSet { if (onQuote == nil) != (oldValue == nil) { blocks.forEach(wireQuote) } }
  }
  var onHeightChange: (() -> Void)?
  var onRevealFinished: (() -> Void)?
  var reveals = false
  /// Only for its height: nothing in it loads.
  var measures = false
  var services: AnswerServices?

  private var width: CGFloat = 0
  private var segments: [AnswerSegment] = []
  private var blocks: [UIView & AnswerBlock] = []
  private var parsed: (text: String, streaming: Bool, wraps: Int)?
  private var scale: CGFloat = 1
  private var identity: String?
  private static let gap: CGFloat = 10

  init() {
    super.init(frame: .zero)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func setWidth(_ value: CGFloat) {
    guard abs(value - width) > 0.5 else { return }
    width = value
    invalidateIntrinsicContentSize()
    setNeedsLayout()
  }

  var isRevealing: Bool { blocks.contains { ($0 as? AnswerProse)?.view.isRevealing ?? false } }

  func show(_ text: String, streaming: Bool, identity: String, scale: CGFloat = 1) {
    self.scale = scale
    let wraps = AnswerWrappedCode.wrapped
    if parsed?.text != text || parsed?.streaming != streaming || parsed?.wraps != wraps.count {
      parsed = (text, streaming, wraps.count)
      segments = AnswerSegment.parse(text.trimmingCharacters(in: .whitespacesAndNewlines), streaming: streaming, wrapped: wraps)
      if segments.isEmpty { segments = [.prose("")] }
    }
    let fresh = identity != self.identity
    self.identity = identity
    for (index, segment) in segments.enumerated() {
      let key = segments.count == 1 ? identity : "\(identity)#\(index)"
      if index < blocks.count {
        if !fresh || blocks[index] is AnswerProse, update(blocks[index], segment, key, index, streaming, scale) { continue }
        blocks[index].removeFromSuperview()
        blocks[index] = make(segment, key)
      } else {
        blocks.append(make(segment, key))
      }
      addSubview(blocks[index])
      _ = update(blocks[index], segment, key, index, streaming, scale)
    }
    while blocks.count > segments.count { blocks.removeLast().removeFromSuperview() }
    invalidateIntrinsicContentSize()
    setNeedsLayout()
  }

  /// False when the block there draws something else.
  private func update(_ block: UIView, _ segment: AnswerSegment, _ key: String, _ index: Int, _ streaming: Bool, _ scale: CGFloat) -> Bool {
    switch (segment, block) {
    case (.prose(let text), let block as AnswerProse):
      let last = index == segments.count - 1
      block.view.measures = measures
      block.view.reveals = reveals && last
      block.view.links = services?.links
      block.view.pictures = services
      if width > 0 { block.view.setWidth(width) }
      block.view.show(text, streaming: streaming && last, identity: key, scale: scale)
      return true
    case (.callout(let kind, let body), let block as AnswerCallout) where block.kind == kind:
      wire(block.body)
      block.body.show(body, streaming: false, identity: key, scale: scale)
      return true
    case (.details(let summary, _, let body), let block as AnswerDetails) where block.key == key:
      wire(block.body)
      block.show(summary: summary, body: body, scale: scale)
      return true
    case (_, let block as AnswerFixed): return block.segment == segment
    default: return false
    }
  }

  private func make(_ segment: AnswerSegment, _ key: String) -> UIView & AnswerBlock {
    let changed: () -> Void = { [weak self] in
      guard let self else { return }
      self.invalidateIntrinsicContentSize()
      self.setNeedsLayout()
      self.onHeightChange?()
    }
    switch segment {
    case .prose:
      let block = AnswerProse()
      block.view.onOpenURL = { [weak self] in self?.onOpenURL?($0) }
      block.view.onOpenPath = { [weak self] in self?.onOpenPath?($0) }
      block.view.onHeightChange = changed
      block.view.onRevealFinished = { [weak self] in self?.onRevealFinished?() }
      wireQuote(block)
      block.view.onWrapCode = { [weak self] in self?.wrap($0, true) }
      return block
    case .code(let language, let code):
      let block = AnswerWrappedCode(language: language, code: code, scale: scale) { [weak self] in self?.wrap(code, false) }
      return AnswerFixed(segment, block, height: block.height)
    case .callout(let kind, _):
      return AnswerCallout(kind)
    case .details(_, let open, _):
      return AnswerDetails(key: key, open: open, changed: changed)
    case .webhook(let hook):
      let card = services?.webhookCard?(hook)
      return AnswerFixed(segment, card, height: { card?.height(width: $0) ?? 0 })
    case .visual(let file, let title):
      let height = AnswerVisual.height
      return AnswerFixed(segment, measures ? nil : AnswerVisual(file: file, title: title, services: services, openURL: { [weak self] in self?.onOpenURL?($0) }), height: { _ in height })
    case .mermaid(let source):
      if MermaidView.failed.contains(source) { return AnswerFixed(segment, AnswerCode(source), height: AnswerCode(source).height) }
      return AnswerFixed(
        segment, measures ? nil : AnswerMermaid(source, services: services) { [weak self] in
          // A drawing pele refused comes back as its source.
          if MermaidView.failed.contains(source) { self?.remake(segment) }
          changed()
        }, height: { AnswerMermaid.height(source, width: $0) })
    case .image(let image):
      let gated = AnswerPicture.isGated(image.source)
      return AnswerFixed(
        segment, measures ? nil : AnswerPicture(image, services: services) { [weak self] in
          self?.remake(segment)
          changed()
        }, height: { _ in gated && !AnswerServices.approved.contains(image.source) ? AnswerPicture.gateHeight : AnswerPicture.size.height })
    case .carousel(let images):
      return AnswerFixed(segment, measures ? nil : AnswerCarousel(images, services: services), height: { AnswerCarousel.height(images, width: $0) })
    }
  }

  /// Wraps a code block's lines, or lets them run off the side again.
  private func wrap(_ code: String, _ on: Bool) {
    let code = code.trimmingCharacters(in: .newlines)
    if on { AnswerWrappedCode.wrapped.insert(code) } else { AnswerWrappedCode.wrapped.remove(code) }
    guard let parsed, let identity else { return }
    show(parsed.text, streaming: parsed.streaming, identity: identity, scale: scale)
    onHeightChange?()
  }

  /// Makes one part again: a picture was let in, or a drawing turned out to be code.
  private func remake(_ segment: AnswerSegment) {
    guard let index = segments.firstIndex(of: segment), index < blocks.count else { return }
    blocks[index].removeFromSuperview()
    blocks[index] = make(segment, "\(identity ?? "")#\(index)")
    addSubview(blocks[index])
    setNeedsLayout()
  }

  private func wireQuote(_ block: UIView) {
    let quote: ((String) -> Void)? = onQuote == nil ? nil : { [weak self] in self?.onQuote?($0) }
    switch block {
    case let block as AnswerProse: block.view.onQuote = quote
    case let block as AnswerCallout: block.body.onQuote = quote
    case let block as AnswerDetails: block.body.onQuote = quote
    default: break
    }
  }

  private func wire(_ body: AnswerBodyView) {
    body.measures = measures
    body.services = services
    body.onOpenURL = { [weak self] in self?.onOpenURL?($0) }
    body.onOpenPath = { [weak self] in self?.onOpenPath?($0) }
    body.onQuote = onQuote == nil ? nil : { [weak self] in self?.onQuote?($0) }
    body.onHeightChange = { [weak self] in
      self?.invalidateIntrinsicContentSize()
      self?.setNeedsLayout()
      self?.onHeightChange?()
    }
  }

  func height(width: CGFloat) -> CGFloat {
    let heights = blocks.map { $0.height(width: width) }.filter { $0 > 0 }
    return ceil(heights.reduce(0, +) + Self.gap * CGFloat(max(0, heights.count - 1)))
  }

  override var intrinsicContentSize: CGSize {
    CGSize(width: UIView.noIntrinsicMetric, height: width > 0 ? height(width: width) : 0)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    if bounds.width > 0 { setWidth(bounds.width) }
    var y: CGFloat = 0
    for block in blocks {
      let height = block.height(width: bounds.width)
      block.frame = CGRect(x: 0, y: y, width: bounds.width, height: height)
      if height > 0 { y += height + Self.gap }
    }
  }
}

// MARK: Blocks

final class AnswerProse: UIView, AnswerBlock {
  let view = ChatAnswerMarkdownView()

  init() {
    super.init(frame: .zero)
    addSubview(view)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func height(width: CGFloat) -> CGFloat {
    view.setWidth(width)
    return view.intrinsicContentSize.height
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    view.frame = bounds
  }
}

/// A block whose content never changes: another segment there makes another block.
final class AnswerFixed: UIView, AnswerBlock {
  let segment: AnswerSegment
  private let content: UIView?
  private let measure: (CGFloat) -> CGFloat

  init(_ segment: AnswerSegment, _ content: UIView?, height: @escaping (CGFloat) -> CGFloat) {
    self.segment = segment
    self.content = content
    measure = height
    super.init(frame: .zero)
    if let content { addSubview(content) }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func height(width: CGFloat) -> CGFloat { measure(width) }

  override func layoutSubviews() {
    super.layoutSubviews()
    content?.frame = bounds
  }
}

/// A GitHub alert: a ruled block with its kind's colour, icon and name.
final class AnswerCallout: UIView, AnswerBlock {
  let kind: AnswerSegment.Callout
  let body = AnswerBodyView()
  private let rule = UIView()
  private let icon: LucideView
  private let title: TextLabel

  init(_ kind: AnswerSegment.Callout) {
    self.kind = kind
    let (color, glyph, name): (UIColor, Lucide, String) =
      switch kind {
      case .note: (Palette.accentBlue, .info, String(localized: "components.markdownCallout.note", defaultValue: "Note"))
      case .tip: (Palette.statusGreen, .lightbulb, String(localized: "components.markdownCallout.tip", defaultValue: "Tip"))
      case .insight: (Palette.statusGreen, .lightbulb, "Insight")
      case .important:
        (Palette.statusPurple, .messageSquareWarning, String(localized: "components.markdownCallout.important", defaultValue: "Important"))
      case .warning: (Palette.statusAmber, .triangleAlert, String(localized: "components.markdownCallout.warning", defaultValue: "Warning"))
      case .caution: (Palette.statusRed, .octagonAlert, String(localized: "components.markdownCallout.caution", defaultValue: "Caution"))
      }
    icon = LucideView(glyph, size: 15, strokeWidth: 2.2, color: color)
    title = TextLabel(name, size: ChatProse.metaSize, weight: .semibold, color: color, lines: 1)
    super.init(frame: .zero)
    rule.backgroundColor = color
    rule.layer.cornerRadius = 1.5
    [rule, icon, title, body].forEach { $0.translatesAutoresizingMaskIntoConstraints = true; addSubview($0) }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var head: CGFloat { ceil(title.intrinsicContentSize.height) + 4 }

  func height(width: CGFloat) -> CGFloat { head + 6 + body.height(width: width - 14) + 6 }

  override func layoutSubviews() {
    super.layoutSubviews()
    rule.frame = CGRect(x: 0, y: 0, width: 3, height: bounds.height)
    icon.frame = CGRect(x: 14, y: 4 + (head - 4 - 15) / 2, width: 15, height: 15)
    title.frame = CGRect(x: 35, y: 4, width: bounds.width - 35, height: head - 4)
    body.frame = CGRect(x: 14, y: head + 6, width: bounds.width - 14, height: body.height(width: bounds.width - 14))
  }
}

/// A `<details>` section: its summary, and what it holds once opened.
final class AnswerDetails: UIView, AnswerBlock {
  /// What the reader opened or closed, by answer and place in it: a row scrolled away and back stays as it was.
  private static var opened: [String: Bool] = [:]

  let key: String
  let body = AnswerBodyView()
  private let written: Bool
  private let header = UIButton(configuration: .plain())
  private let chevron = LucideView(.chevronRight, size: 14, strokeWidth: 2.2, color: Palette.textSecondary)
  private static let headerHeight: CGFloat = 40
  private var isOpen: Bool { Self.opened[key] ?? written }

  init(key: String, open: Bool, changed: @escaping () -> Void) {
    self.key = key
    written = open
    super.init(frame: .zero)
    layer.cornerRadius = Radius.control
    layer.cornerCurve = .continuous
    layer.borderWidth = 1 / UIScreen.main.scale
    layer.borderColor = Palette.borderSubtle.cgColor
    clipsToBounds = true
    header.configuration?.baseForegroundColor = Palette.textPrimary
    header.configuration?.contentInsets = .init(top: 0, leading: 12, bottom: 0, trailing: 34)
    header.configuration?.titleLineBreakMode = .byTruncatingTail
    header.contentHorizontalAlignment = .leading
    header.addAction(
      UIAction { [weak self] _ in
        guard let self else { return }
        Self.opened[self.key] = !self.isOpen
        self.sync()
        changed()
      }, for: .primaryActionTriggered)
    chevron.translatesAutoresizingMaskIntoConstraints = true
    chevron.isUserInteractionEnabled = false
    [header, chevron, body].forEach(addSubview)
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: AnswerDetails, _) in
      view.layer.borderColor = Palette.borderSubtle.resolvedColor(with: view.traitCollection).cgColor
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(summary: String, body text: String, scale: CGFloat) {
    var title = AttributedString(summary.isEmpty ? String(localized: "orcaios.chat.details", defaultValue: "Details") : summary)
    title.font = .systemFont(ofSize: ChatProse.bodySize * scale, weight: .medium)
    header.configuration?.attributedTitle = title
    body.show(text, streaming: false, identity: key, scale: scale)
    sync()
  }

  private func sync() {
    body.isHidden = !isOpen
    chevron.transform = isOpen ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
    header.accessibilityTraits = .button
    header.accessibilityValue = isOpen
      ? String(localized: "orcaios.chat.expanded", defaultValue: "Expanded") : String(localized: "orcaios.chat.collapsed", defaultValue: "Collapsed")
    setNeedsLayout()
  }

  func height(width: CGFloat) -> CGFloat {
    Self.headerHeight + (isOpen ? body.height(width: width - 24) + 12 : 0)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight)
    chevron.bounds.size = CGSize(width: 14, height: 14)
    chevron.center = CGPoint(x: bounds.width - 19, y: Self.headerHeight / 2)
    body.frame = CGRect(x: 12, y: Self.headerHeight, width: bounds.width - 24, height: isOpen ? body.height(width: bounds.width - 24) : 0)
  }
}

/// A frame with a corner button that opens what it shows on its own.
class AnswerFrame: UIView {
  let expand = UIButton(configuration: .bordered())

  init(expandLabel: String) {
    super.init(frame: .zero)
    layer.cornerRadius = Radius.surface
    layer.cornerCurve = .continuous
    layer.borderWidth = 1 / UIScreen.main.scale
    layer.borderColor = Palette.borderSubtle.cgColor
    clipsToBounds = true
    expand.configuration?.image = Lucide.maximize2.image(size: 14, strokeWidth: 2.2)
    expand.configuration?.contentInsets = .zero
    expand.configuration?.baseForegroundColor = Palette.textSecondary
    expand.configuration?.baseBackgroundColor = Palette.bgPanel
    expand.accessibilityLabel = expandLabel
    addSubview(expand)
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: AnswerFrame, _) in
      view.layer.borderColor = Palette.borderSubtle.resolvedColor(with: view.traitCollection).cgColor
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    expand.frame = CGRect(x: bounds.width - 34, y: 4, width: 30, height: 30)
    bringSubviewToFront(expand)
  }
}

/// An agent's page at a set height, scrolling inside itself (MobileNativeChatVisual.tsx).
final class AnswerVisual: AnswerFrame {
  static let height: CGFloat = 320 + 24

  private let file: String
  private let name: String
  private let services: AnswerServices?
  private let openURL: (URL) -> Void
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let retry = UIButton(configuration: .plain())
  private var page: ChatVisualView?
  private var task: Task<Void, Never>?
  private var readAt = Date.distantPast

  init(file: String, title: String?, services: AnswerServices?, openURL: @escaping (URL) -> Void) {
    self.file = file
    name = title ?? String(localized: "chat.nativeChatVisual.defaultTitle", defaultValue: "Visualization")
    self.services = services
    self.openURL = openURL
    super.init(
      expandLabel: String(format: String(localized: "chat.nativeChatVisual.openFullscreen", defaultValue: "Open %1$@ full screen"), name))
    backgroundColor = Palette.bgBase
    retry.configuration?.title = String(localized: "chat.nativeChatVisual.unavailable", defaultValue: "Visualization unavailable")
    retry.configuration?.baseForegroundColor = Palette.textMuted
    retry.accessibilityHint = String(localized: "chat.nativeChatVisual.retryHint", defaultValue: "Tries to load it again")
    retry.isHidden = true
    retry.addAction(UIAction { [weak self] _ in self?.load() }, for: .primaryActionTriggered)
    expand.isHidden = true
    expand.addAction(UIAction { [weak self] _ in self?.open() }, for: .primaryActionTriggered)
    addSubview(spinner)
    addSubview(retry)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit { task?.cancel() }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    // The agent may have rewritten it since.
    if window != nil, readAt.timeIntervalSinceNow < -5 { load() }
  }

  private func load() {
    guard let loader = services?.visuals else { return fail() }
    readAt = Date()
    retry.isHidden = true
    if let known = loader.cached(file) { show(known) } else if page == nil { spinner.startAnimating() }
    task?.cancel()
    task = Task { [weak self, file] in
      let read = await loader.read(file)
      guard let self, !Task.isCancelled else { return }
      if let read { self.show(read) } else { self.fail() }
    }
  }

  private func show(_ read: ChatVisualLoader.Page) {
    guard let loader = services?.visuals else { return }
    spinner.stopAnimating()
    let view = page ?? ChatVisualView(loader: loader)
    if page == nil {
      page = view
      view.onOpenURL = openURL
      view.onFailed = { [weak self] in self?.fail() }
      insertSubview(view, at: 0)
      setNeedsLayout()
    }
    view.show(read)
    expand.isHidden = false
  }

  private func fail() {
    spinner.stopAnimating()
    page?.removeFromSuperview()
    page = nil
    expand.isHidden = true
    retry.isHidden = false
  }

  private func open() {
    guard let loader = services?.visuals, let read = loader.cached(file) else { return }
    let view = ChatVisualView(loader: loader)
    let controller = ChatVisualController(title: name, content: view)
    view.onOpenURL = { [weak controller, openURL] url in controller?.dismiss(animated: true) { openURL(url) } }
    view.show(read)
    services?.present?(controller.fullScreen())
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    page?.frame = bounds.insetBy(dx: 12, dy: 12)
    spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
    retry.frame = bounds
  }
}

final class AnswerMermaid: AnswerFrame {
  private let drawing: MermaidView
  private static let inset: CGFloat = 12

  init(_ source: String, services: AnswerServices?, drawn: @escaping () -> Void) {
    drawing = MermaidView(source: source)
    super.init(expandLabel: String(localized: "components.mermaidDiagram.expand", defaultValue: "Expand diagram"))
    backgroundColor = Palette.bgRaised
    drawing.onDrawn = drawn
    addSubview(drawing)
    expand.addAction(
      UIAction { _ in
        let title = String(localized: "components.mermaidDiagram.label", defaultValue: "Mermaid diagram")
        services?.present?(ChatVisualController(title: title, content: MermaidView(source: source, zooms: true), inset: 0).fullScreen())
      }, for: .primaryActionTriggered)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// As drawn before; a first drawing takes a usual size until it is known.
  static func height(_ source: String, width: CGFloat) -> CGFloat {
    if MermaidView.failed.contains(source) { return AnswerCode(source).height(width: width) }
    guard let size = MermaidView.sizes[source], size.width > 0 else { return 220 }
    let room = max(1, width - inset * 2)
    return ceil(size.height * min(1, room / size.width)) + 34 + inset
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    drawing.frame = CGRect(x: Self.inset, y: 34, width: bounds.width - Self.inset * 2, height: max(0, bounds.height - 34 - Self.inset))
  }
}

/// Source that couldn't be drawn, as code.
final class AnswerCode: UIView {
  private let view = ChatAnswerMarkdownView()

  init(_ source: String) {
    super.init(frame: .zero)
    view.measures = true
    view.show("```mermaid\n\(source)\n```", streaming: false, identity: source)
    addSubview(view)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func height(width: CGFloat) -> CGFloat {
    view.setWidth(width)
    return view.intrinsicContentSize.height
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    view.frame = bounds
  }
}

/// A code block with its long lines wrapped: the bar as the rest have it, no line numbers.
final class AnswerWrappedCode: UIView {
  static let symbol = "arrow.turn.down.left"
  /// The blocks the reader wrapped, by their text, until the app closes.
  static var wrapped: Set<String> = []

  private static let padding: CGFloat = 8
  private let bar = UIView()
  private let name: TextLabel
  private let words = TextLabelView()
  private let buttons = UIStackView()

  init(language: String?, code: String, scale: CGFloat, unwrap: @escaping () -> Void) {
    let size = ChatProse.codeSize * scale
    name = TextLabel(
      language ?? String(localized: "components.markdownBlocks.codeLabel", defaultValue: "Code"), size: size, color: Palette.textPrimary, lines: 1)
    name.font = Typography.mono(size)
    super.init(frame: .zero)
    backgroundColor = Palette.bgRaised
    layer.cornerRadius = 8
    layer.cornerCurve = .continuous
    clipsToBounds = true
    bar.backgroundColor = MarkdownTheme().colors.codeBlockBarBackground
    let text = NSMutableAttributedString(attributedString: CodeColors.render(code, language: language, size: size))
    let style = NSMutableParagraphStyle()
    style.lineSpacing = 4
    text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
    words.attributedText = text
    words.isSelectable = true
    words.backgroundColor = .clear
    let copy = Self.button("doc.on.doc", String(localized: "components.markdownBlocks.copyCode", defaultValue: "Copy code"))
    copy.addAction(
      UIAction { [weak copy] _ in
        UIPasteboard.general.string = code
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        copy?.setImage(Self.image("checkmark"), for: .normal)
        Task {
          try? await Task.sleep(for: .seconds(1.5))
          copy?.setImage(Self.image("doc.on.doc"), for: .normal)
        }
      }, for: .touchUpInside)
    let wrap = Self.button(Self.symbol, String(localized: "components.markdownBlocks.disableLineWrap", defaultValue: "Disable line wrap"))
    wrap.tintColor = Palette.accentBlue
    wrap.accessibilityTraits.insert(.selected)
    wrap.addAction(UIAction { _ in unwrap() }, for: .touchUpInside)
    [wrap, copy].forEach(buttons.addArrangedSubview)
    [bar, name, words, buttons].forEach {
      $0.translatesAutoresizingMaskIntoConstraints = true
      addSubview($0)
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private static func image(_ symbol: String) -> UIImage? {
    UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(scale: .small))
  }

  private static func button(_ symbol: String, _ title: String) -> UIButton {
    let button = UIButton()
    button.setImage(image(symbol), for: .normal)
    button.tintColor = .label
    button.accessibilityLabel = title
    button.widthAnchor.constraint(equalToConstant: 40).isActive = true
    return button
  }

  private var barHeight: CGFloat { ceil(name.intrinsicContentSize.height) + Self.padding * 2 }

  func height(width: CGFloat) -> CGFloat {
    words.preferredMaxLayoutWidth = width - Self.padding * 2
    return barHeight + ceil(words.intrinsicContentSize.height) + Self.padding * 2
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let head = barHeight
    bar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: head)
    buttons.frame = CGRect(x: bounds.width - 84, y: 0, width: 80, height: head)
    name.frame = CGRect(x: Self.padding, y: 0, width: max(0, bounds.width - 84 - Self.padding * 2), height: head)
    words.frame = CGRect(x: Self.padding, y: head + Self.padding, width: bounds.width - Self.padding * 2, height: max(0, bounds.height - head - Self.padding * 2))
  }
}

/// A picture in an answer. One on the web waits for the reader: loading it tells its server they are here.
final class AnswerPicture: UIView {
  static let size = CGSize(width: 200, height: 150)
  static let gateHeight: CGFloat = 46

  static func isGated(_ source: String) -> Bool { source.hasPrefix("https://") }

  static func label(_ image: AnswerSegment.Image) -> String {
    if !image.alt.trimmingCharacters(in: .whitespaces).isEmpty { return image.alt }
    return image.source.contains("agent-session-attachments")
      ? String(localized: "chat.nativeChatProse.pastedImage", defaultValue: "Pasted image")
      : String(localized: "chat.nativeChatProse.attachedImage", defaultValue: "Attached image")
  }

  private let thumb: ChatImageThumb?
  private let chip: RemoteImageChip?

  init(_ image: AnswerSegment.Image, services: AnswerServices?, allowed: @escaping () -> Void) {
    if Self.isGated(image.source), !AnswerServices.approved.contains(image.source) {
      thumb = nil
      chip = RemoteImageChip(image) {
        AnswerServices.approved.insert(image.source)
        allowed()
      }
    } else {
      let thumb = ChatImageThumb(label: Self.label(image))
      let loader = services?.images
      if let known = loader?.cached(image.source) {
        thumb.show(known)
      } else {
        thumb.read { again in await loader?.image(image.source, again: again) }
      }
      thumb.onOpen = { services?.openImage?(image.source) }
      self.thumb = thumb
      chip = nil
    }
    super.init(frame: .zero)
    if let thumb { addSubview(thumb) }
    if let chip { addSubview(chip) }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    thumb?.frame = CGRect(origin: .zero, size: bounds.width < Self.size.width ? bounds.size : Self.size)
    if let chip {
      let wide = min(bounds.width, chip.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width)
      chip.frame = CGRect(x: 0, y: 0, width: wide, height: bounds.height)
    }
  }
}

/// "[alt] host · Load image", and the address to copy.
private final class RemoteImageChip: UIView {
  init(_ image: AnswerSegment.Image, load: @escaping () -> Void) {
    super.init(frame: .zero)
    backgroundColor = Palette.bgPanel
    layer.cornerRadius = Radius.control
    layer.cornerCurve = .continuous
    layer.borderWidth = 1 / UIScreen.main.scale
    layer.borderColor = Palette.borderSubtle.cgColor
    let host = URL(string: image.source)?.host() ?? image.source
    let alt = image.alt.trimmingCharacters(in: .whitespaces)
    let words = UIStackView(
      arrangedSubviews: (alt.isEmpty ? [] : [TextLabel(alt, size: 12, color: Palette.textPrimary, lines: 1)])
        + [TextLabel(host, size: 11, color: Palette.textSecondary, lines: 1)])
    words.axis = .vertical
    words.arrangedSubviews.forEach { $0.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal) }
    let button = UIButton(configuration: .bordered())
    button.configuration?.buttonSize = .mini
    var title = AttributedString(String(localized: "markdown.remoteImage.load", defaultValue: "Load image"))
    title.font = .systemFont(ofSize: 12, weight: .medium)
    button.configuration?.attributedTitle = title
    button.configuration?.baseForegroundColor = Palette.textPrimary
    button.accessibilityLabel = "\(button.configuration?.title ?? ""): \(alt.isEmpty ? host : "\(alt) (\(host))")"
    button.addAction(UIAction { _ in load() }, for: .primaryActionTriggered)
    let copy = UIButton(configuration: .plain())
    copy.configuration?.contentInsets = .init(top: 8, leading: 6, bottom: 8, trailing: 6)
    func settle(_ button: UIButton, copied: Bool) {
      button.configuration?.image = (copied ? Lucide.check : .copy).image(size: 14, strokeWidth: 2)
      button.accessibilityLabel = copied
        ? String(localized: "markdown.remoteImage.copied", defaultValue: "Copied URL")
        : String(localized: "markdown.remoteImage.copyUrl", defaultValue: "Copy image URL")
    }
    copy.configuration?.baseForegroundColor = Palette.textSecondary
    settle(copy, copied: false)
    copy.addAction(
      UIAction { [weak copy] _ in
        ChatClipboard.copy(image.source)
        guard let copy else { return }
        settle(copy, copied: true)
        Task { [weak copy] in
          try? await Task.sleep(for: .seconds(1.5))
          if let copy { settle(copy, copied: false) }
        }
      }, for: .primaryActionTriggered)
    let row = UIStackView(arrangedSubviews: [LucideView(.image, size: 15, strokeWidth: 2, color: Palette.textSecondary), words, button, copy])
    row.alignment = .center
    row.spacing = Spacing.sm
    row.setCustomSpacing(0, after: button)
    row.translatesAutoresizingMaskIntoConstraints = false
    [button, copy].forEach { $0.setContentCompressionResistancePriority(.required, for: .horizontal) }
    addSubview(row)
    NSLayoutConstraint.activate([
      row.centerYAnchor.constraint(equalTo: centerYAnchor),
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
      row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
    ])
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: RemoteImageChip, _) in
      view.layer.borderColor = Palette.borderSubtle.resolvedColor(with: view.traitCollection).cgColor
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Several pictures, one at a time.
final class AnswerCarousel: UIView {
  private let images: [AnswerSegment.Image]
  private let services: AnswerServices?
  private var stage: AnswerPicture?
  private let caption = TextLabel(size: ChatProse.metaSize, color: Palette.textSecondary, lines: 2)
  private let counter = TextLabel(size: ChatProse.metaSize, color: Palette.textSecondary, lines: 1)
  private let back = UIButton(configuration: .plain())
  private let forward = UIButton(configuration: .plain())
  private var index = 0

  static func height(_ images: [AnswerSegment.Image], width: CGFloat) -> CGFloat {
    AnswerPicture.size.height + 16 + (images.contains { $0.title?.isEmpty == false } ? 40 : 0) + (images.count > 1 ? 40 : 0)
  }

  init(_ images: [AnswerSegment.Image], services: AnswerServices?) {
    self.images = images
    self.services = services
    super.init(frame: .zero)
    layer.cornerRadius = Radius.control
    layer.cornerCurve = .continuous
    layer.borderWidth = 1 / UIScreen.main.scale
    layer.borderColor = Palette.borderSubtle.cgColor
    accessibilityLabel = String(localized: "components.markdownCarousel.label", defaultValue: "Image carousel")
    caption.textAlignment = .center
    counter.textAlignment = .center
    counter.font = .monospacedDigitSystemFont(ofSize: ChatProse.metaSize, weight: .regular)
    for (button, glyph, words, step) in [
      (back, Lucide.chevronLeft, String(localized: "components.markdownCarousel.previous", defaultValue: "Previous image"), -1),
      (forward, Lucide.chevronRight, String(localized: "components.markdownCarousel.next", defaultValue: "Next image"), 1),
    ] {
      button.configuration?.image = glyph.image(size: 16, strokeWidth: 2)
      button.configuration?.baseForegroundColor = Palette.textPrimary
      button.accessibilityLabel = words
      button.addAction(
        UIAction { [weak self] _ in
          guard let self else { return }
          self.show((self.index + step + self.images.count) % self.images.count)
        }, for: .primaryActionTriggered)
    }
    for view in [caption, counter, back, forward] {
      view.translatesAutoresizingMaskIntoConstraints = true
      addSubview(view)
    }
    [counter, back, forward].forEach { $0.isHidden = images.count < 2 }
    show(0)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func show(_ next: Int) {
    index = next
    stage?.removeFromSuperview()
    let stage = AnswerPicture(images[next], services: services) { [weak self] in self?.show(next) }
    self.stage = stage
    addSubview(stage)
    caption.text = images[next].title
    counter.text = "\(next + 1) / \(images.count)"
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let size = AnswerPicture.size
    stage?.frame = CGRect(x: max(8, (bounds.width - size.width) / 2), y: 8, width: min(size.width, bounds.width - 16), height: size.height)
    var y = 8 + size.height
    if images.contains(where: { $0.title?.isEmpty == false }) {
      caption.frame = CGRect(x: 8, y: y + 4, width: bounds.width - 16, height: 36)
      y += 40
    }
    back.frame = CGRect(x: bounds.midX - 70, y: y + 4, width: 36, height: 36)
    counter.frame = CGRect(x: bounds.midX - 34, y: y + 4, width: 68, height: 36)
    forward.frame = CGRect(x: bounds.midX + 34, y: y + 4, width: 36, height: 36)
  }
}
