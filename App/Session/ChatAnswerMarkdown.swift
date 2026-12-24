import Litext
import MarkdownParser
import MarkdownView
import OrcaCore
import UIKit

/// An answer's Markdown, drawn by MarkdownView (FlowDown's renderer): headings, lists, tables, quotes and
/// code blocks highlighted in Xcode's palette, new words fading in while the answer streams. It reports
/// its height for the width it is given, so a chat row sizes without a second layout pass.
final class ChatAnswerMarkdownView: UIView {
  /// A tapped link, or a file path written as code.
  var onOpenURL: ((URL) -> Void)?
  var onOpenPath: ((String) -> Void)?
  /// Selected words the reader chose to quote.
  var onQuote: ((String) -> Void)? {
    didSet { markdown.onQuote = onQuote }
  }
  /// All the words here in plain text, for a menu that translates them whole; without it only the selected ones.
  var wholeText: (() -> String)? {
    didSet { markdown.wholeText = wholeText }
  }
  /// Says which paths are files, and draws them as links once they are known to be.
  var links: ChatFileLinks? {
    didSet {
      guard links !== oldValue else { return }
      if let oldValue { NotificationCenter.default.removeObserver(self, name: ChatFileLinks.changed, object: oldValue) }
      if let links {
        NotificationCenter.default.addObserver(self, selector: #selector(relink), name: ChatFileLinks.changed, object: links)
      }
    }
  }
  /// Draws the pictures in tables; without it they are links.
  var pictures: AnswerServices? {
    didSet {
      guard pictures !== oldValue else { return }
      NotificationCenter.default.removeObserver(self, name: ChatImageLoader.retried, object: nil)
      if let loader = pictures?.images {
        NotificationCenter.default.addObserver(self, selector: #selector(redrawPictures), name: ChatImageLoader.retried, object: loader)
      }
    }
  }
  /// Wraps the long lines of a code block; without it the block has no such button.
  var onWrapCode: ((String) -> Void)? {
    didSet { if (oldValue == nil) != (onWrapCode == nil) { markdown.codeBlockActionProvider = onWrapCode == nil ? nil : self } }
  }
  /// The content's height changed after it was laid out (a stream added a line): the row should re-measure.
  var onHeightChange: (() -> Void)?

  private let markdown = ReportingStreamView()
  private var lastTap = (target: "", at: CFTimeInterval(0))
  private var width: CGFloat = 0
  private var shown: String?
  private var themeKey: ChatTextSettings?
  private var typeScale: CGFloat = 1
  private var appliedTypeScale: CGFloat = 1

  init() {
    super.init(frame: .zero)
    markdown.throttleInterval = 1 / 20
    markdown.onApplied = { [weak self] in self?.contentChanged() }
    markdown.linkHandler = { [weak self] payload, _, _ in
      guard let self else { return }
      let target: String =
        switch payload {
        case .url(let url): url.absoluteString
        case .string(let text): text
        }
      // A table inside a list can deliver one tap twice.
      let now = CACurrentMediaTime()
      if self.lastTap.target == target, now - self.lastTap.at < 0.5 { return }
      self.lastTap = (target, now)
      if self.tapPicture(target) { return }
      if target.hasPrefix(ChatLinkText.pathScheme) {
        self.onOpenPath?(String(target.dropFirst(ChatLinkText.pathScheme.count)).removingPercentEncoding ?? "")
      } else if let file = ChatPathReference.destination(target) {
        self.onOpenPath?(file.text)
      } else if let url = URL(string: target) {
        self.onOpenURL?(url)
      }
    }
    addSubview(markdown)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// The width the text wraps at; set before `show` so the first measure is right.
  func setWidth(_ value: CGFloat) {
    guard abs(value - width) > 0.5 else { return }
    width = value
    invalidateIntrinsicContentSize()
  }

  /// Done typing out a reply that arrived whole.
  var onRevealFinished: (() -> Void)?

  /// Words that arrive in one piece (or a big jump) type out over a moment, as ChatGPT's do, instead of
  /// landing as a block. Set by the chat for replies arriving now, not for history scrolled to.
  var reveals = false

  /// Drawn as an aside, in the quiet colour; set before the first `show`.
  var isMuted = false

  /// A copy that never shows, kept to measure rows before they do: its words land whole and at once, so
  /// the height read right after `show` is the final one.
  var measures = false

  private var target: (text: String, streaming: Bool, identity: String)?
  private var revealed = 0
  private var revealLink: CADisplayLink?

  func show(_ raw: String, streaming: Bool, identity: String, scale: CGFloat = 1) {
    typeScale = scale
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let fresh = markdown.streamIdentity != AnyHashable(identity)
    // How far the words already on screen go; a new reply starts from nothing.
    let from = fresh ? 0 : (revealLink != nil ? revealed : (shown?.count ?? 0))
    let jump = text.count - from
    guard reveals, jump > 24 else {
      stopReveal()
      apply(text, streaming: streaming, identity: identity)
      return
    }
    target = (text, streaming, identity)
    revealed = from
    if fresh { apply("", streaming: true, identity: identity) }
    if revealLink == nil {
      let link = CADisplayLink(target: self, selector: #selector(revealStep))
      link.add(to: .main, forMode: .common)
      revealLink = link
    }
  }

  @objc private func revealStep() {
    guard let target else { return stopReveal() }
    let total = target.text.count
    // Quick: a long reply still finishes in about a second.
    revealed = min(total, revealed + max(3, Int((Double(total) / 70).rounded(.up))))
    if revealed >= total {
      stopReveal()
      apply(target.text, streaming: target.streaming, identity: target.identity)
      contentChanged()
      if !target.streaming { onRevealFinished?() }
      return
    }
    apply(String(target.text.prefix(revealed)), streaming: true, identity: target.identity)
  }

  private func stopReveal() {
    revealLink?.invalidate()
    revealLink = nil
    target = nil
  }

  /// Still typing out.
  var isRevealing: Bool { revealLink != nil }

  private func apply(_ text: String, streaming: Bool, identity: String) {
    let settings = ChatTextSettings.current
    let themeChanged = settings != themeKey || typeScale != appliedTypeScale
    if themeChanged {
      themeKey = settings
      appliedTypeScale = typeScale
      var theme = Self.theme(settings, scale: typeScale)
      if isMuted {
        theme.colors.body = Palette.textMuted
        theme.colors.code = Palette.textSecondary
      }
      markdown.theme = theme
    }
    let animates = streaming && !measures
    let first = markdown.streamIdentity != AnyHashable(identity)
    guard first || themeChanged || text != shown || markdown.isStreaming != animates || pictureStates != drawnStates else { return }
    // A row put to another reply sizes itself as it comes on screen; only the same reply growing (streaming
    // or typing out) needs the list told.
    grows = !first
    markdown.streamIdentity = identity
    markdown.isStreaming = animates
    shown = text
    isShownWhole = !streaming
    let linked = linking(text)
    shownLinked = linked
    let content = content(linked, streaming: streaming)
    if first || !animates {
      markdown.setContentImmediately(content)
    } else {
      markdown.setContent(content)
    }
    invalidateIntrinsicContentSize()
  }

  private var shownLinked: String?
  private var isShownWhole = false

  private func linking(_ text: String) -> String {
    let text = BotMention.plain(text)
    return links?.linking(text, asks: isShownWhole && !measures) ?? ChatLinkText.linking(text) { $0.looksLikeFile }
  }

  /// What is known about the files changed: the same words, with other links.
  @objc private func relink() {
    guard let shown, revealLink == nil else { return }
    let linked = linking(shown)
    guard linked != shownLinked else { return }
    shownLinked = linked
    grows = true
    markdown.setContentImmediately(content(linked, streaming: !isShownWhole))
    invalidateIntrinsicContentSize()
  }

  // MARK: Pictures in tables

  private var tablePictures: [String] = []
  private var drawnStates: [ChatTablePictures.State] = []
  private var reading: Set<String> = []

  private var pictureStates: [ChatTablePictures.State] {
    guard let pictures else { return [] }
    return tablePictures.map { ChatTablePictures.state($0, pictures) }
  }

  private func content(_ linked: String, streaming: Bool) -> MarkdownContent {
    let text = AnswerSegment.breakingLines(linked)
    tablePictures = pictures == nil ? [] : AnswerSegment.tablePictures(linked).map(\.source)
    if !measures { tablePictures.forEach { readPicture($0) } }
    drawnStates = pictureStates
    guard text.contains("![") else { return MarkdownContent(markdown: text, theme: markdown.theme, isStreaming: streaming) }
    return ChatTablePictures.content(text, theme: markdown.theme, streaming: streaming, services: pictures)
  }

  private func readPicture(_ source: String) {
    guard let pictures, let loader = pictures.images, !reading.contains(source),
      ChatTablePictures.state(source, pictures) == .loading
    else { return }
    reading.insert(source)
    Task { [weak self] in
      _ = await loader.image(source)
      self?.reading.remove(source)
      self?.redrawPictures()
    }
  }

  @objc private func redrawPictures() {
    // One typing out draws what has come with its next words.
    guard let shownLinked, revealLink == nil, pictureStates != drawnStates else { return }
    grows = true
    markdown.setContentImmediately(content(shownLinked, streaming: !isShownWhole))
    invalidateIntrinsicContentSize()
  }

  /// True when the link was a picture in a table: opens it, lets it in, or asks for it again.
  private func tapPicture(_ target: String) -> Bool {
    guard let pictures, tablePictures.contains(target) else { return false }
    UISelectionFeedbackGenerator().selectionChanged()
    switch ChatTablePictures.state(target, pictures) {
    case .shown: pictures.openImage?(target)
    case .gated:
      AnswerServices.approved.insert(target)
      redrawPictures()
    case .failed:
      pictures.images?.forgetFailure(target)
      redrawPictures()
    case .loading: break
    }
    return true
  }

  /// The row is told only when the words need a height the row doesn't have now. Comparing with the laid-out
  /// height, not the last measure, keeps a reused row from re-measuring on every pass.
  private var grows = false

  private func contentChanged() {
    invalidateIntrinsicContentSize()
    // A row sized while the words were still empty lays this view out 0 tall; that row has to hear too.
    guard grows, window != nil, bounds.width > 0 else { return }
    if abs(intrinsicContentSize.height - bounds.height) > 0.5 { onHeightChange?() }
  }

  override var intrinsicContentSize: CGSize {
    guard width > 0 else { return CGSize(width: UIView.noIntrinsicMetric, height: 0) }
    return CGSize(width: UIView.noIntrinsicMetric, height: ceil(markdown.boundingSize(for: width).height))
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    if bounds.width > 0 { setWidth(bounds.width) }
    markdown.frame = bounds
  }

  /// The chat's prose on MarkdownView: the reader's font and size, the official colours.
  private static func theme(_ settings: ChatTextSettings, scale: CGFloat) -> MarkdownTheme {
    var theme = MarkdownTheme()
    let size = ChatProse.bodySize * scale
    theme.fonts.body = settings.bodyFont(ofSize: size)
    theme.fonts.bold = settings.bodyFont(ofSize: size, weight: .semibold)
    theme.fonts.italic = UIFont.italicSystemFont(ofSize: size)
    theme.fonts.codeInline = Typography.mono(ChatProse.codeSize * scale)
    theme.fonts.code = Typography.mono(ChatProse.codeSize * scale)
    theme.fonts.largeTitle = settings.bodyFont(ofSize: size * 1.3, weight: .bold)
    theme.fonts.title = settings.bodyFont(ofSize: size * 1.12, weight: .semibold)
    theme.fonts.footnote = settings.bodyFont(ofSize: size * 0.85)
    theme.colors.body = Palette.chatForegroundStrong
    theme.colors.highlight = Palette.accentBlue
    theme.colors.emphasis = Palette.accentBlue
    theme.colors.code = Palette.textPrimary
    theme.colors.codeBackground = Palette.bgRaised
    theme.colors.codeBlockBackground = Palette.bgRaised
    theme.spacings.general = 8 * settings.lineFactor
    theme.spacings.paragraph = 12 * settings.lineFactor
    return theme
  }
}

extension ChatAnswerMarkdownView: CodeBlockActionProvider {
  func codeBlockActions(forLanguage language: String?) -> [CodeBlockAction] {
    [
      CodeBlockAction(
        title: String(localized: "components.markdownBlocks.wrapLines", defaultValue: "Wrap lines"), systemImage: AnswerWrappedCode.symbol
      ) { [weak self] block in self?.onWrapCode?(block.content) }
    ]
  }
}

/// A stream view that says when a new document has been laid out, so its row can re-measure.
private final class ReportingStreamView: MarkdownStreamView {
  var onApplied: (() -> Void)?
  var onQuote: ((String) -> Void)?
  var wholeText: (() -> String)?

  /// The selection's menu: the system's (Copy, Look Up, Share) with Quote after Copy, which puts the selected
  /// words over the composer as a quote, and Translate, which the system leaves out of text drawn this way.
  override func textLabelView(
    _ label: TextLabelView, editMenuForSelection range: NSRange, suggestedActions: [UIMenuElement]
  ) -> UIMenu? {
    let selected = { [weak label] in label?.selectionGroup?.selectedPlainText() ?? label?.selectedPlainText() }
    var added: [UIMenuElement] = []
    if let onQuote {
      added.append(UIAction(
        title: String(localized: "orcaios.chat.quote", defaultValue: "Quote"), image: UIImage(systemName: "text.quote")
      ) { [weak label] _ in
        guard let text = selected() else { return }
        label?.clearSelection()
        onQuote(text)
      })
    }
    added.append(ChatTranslate.action { [weak label] in
      guard let label, let text = selected() else { return }
      let words = label.textLayout.rects(for: range).map(label.textLayout.viewRect(fromLayoutRect:))
      ChatTranslate.show(text, from: label, at: words.reduce(.null) { $0.union($1) })
    })
    var actions = ChatTranslate.removed(from: suggestedActions)
    actions.insert(contentsOf: added, at: min(1, actions.count))
    if let wholeText {
      let title = String(localized: "orcaios.chat.translateAll", defaultValue: "Translate All")
      actions.insert(ChatTranslate.action(title: title) { [weak self, weak label] in
        guard let self else { return }
        label?.clearSelection()
        ChatTranslate.show(wholeText(), from: self, at: bounds)
      }, at: 0)
    }
    return UIMenu(children: actions)
  }

  override func applyDocument(_ document: NSAttributedString, newContextViews: [UIView], animated: Bool) {
    super.applyDocument(document, newContextViews: newContextViews, animated: animated)
    onApplied?()
  }
}
