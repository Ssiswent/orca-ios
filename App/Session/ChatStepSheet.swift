import MarkdownView
import OrcaCore
import UIKit

/// Code drawn in the app's syntax colours.
@MainActor enum CodeColors {
  /// Past this a file reads plain: colouring it would hold the page up.
  static let limit = 60_000

  static func render(_ code: String, language: String?, size: CGFloat = 12, color: UIColor = Palette.textPrimary) -> NSAttributedString {
    let font = Typography.mono(size)
    guard let language, code.utf16.count <= limit else {
      return NSAttributedString(string: code, attributes: [.font: font, .foregroundColor: color])
    }
    var theme = MarkdownTheme()
    theme.fonts.code = font
    theme.colors.code = color
    let text = CodeHighlighter.current.highlight(key: nil, content: code, language: language).apply(to: code, with: theme)
    text.removeAttribute(.paragraphStyle, range: NSRange(location: 0, length: text.length))
    return text
  }
}

/// One step's page: what it ran, what came back or what it changed, to read and to copy
/// (MobileNativeChatToolLineSheet.tsx).
final class ToolStepController: UIViewController {
  struct Links {
    var openFile: ((String) -> Void)?
    var files: ChatFileLinks?
    var openURL: ((URL) -> Void)?
  }

  private var call: TranscriptItem.ToolCall
  private let task: ChatBackgroundRun?
  /// Reads the step whole from the host; nil when the transcript is all there is.
  private let load: (() async -> TranscriptItem.ToolCall?)?
  private let links: Links
  private let line: ToolLine
  private let stack = UIStackView()
  private enum Reading { case none, loading, failed, whole }
  private var reading: Reading = .none
  /// Output shown before "Show full output".
  private static let shownLimit = 4000

  init(call: TranscriptItem.ToolCall, task: ChatBackgroundRun?, load: (() async -> TranscriptItem.ToolCall?)?, links: Links) {
    self.call = call
    self.task = task
    self.load = load
    self.links = links
    line = call.line
    super.init(nibName: nil, bundle: nil)
    title = ToolStepWords.sentence(line)
    navigationItem.subtitle = ToolStepWords.status(call, task: task)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// A step with nothing beyond its row to show.
  static func hasDetail(_ call: TranscriptItem.ToolCall, task: ChatBackgroundRun?) -> Bool {
    let line = call.line
    return call.output?.isEmpty == false || line.command != nil || !call.searchResults.isEmpty || call.subagentPrompt != nil
      || call.input.objectValue?.isEmpty == false && line.category == .integration
      || task.map { $0.sentence != nil || $0.output != nil || $0.outputFile != nil } ?? false
  }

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
    draw()
    if call.outputTruncated { read() }
  }

  /// Copying waits for the whole output, so what is copied isn't cut short.
  private func read() {
    guard let load, reading != .loading else { return }
    reading = .loading
    draw()
    Task { [weak self] in
      let whole = await load()
      guard let self else { return }
      if let whole {
        self.call.output = whole.output
        self.call.outputTruncated = whole.outputTruncated
        self.call.outputBytes = whole.outputBytes
        self.reading = .whole
      } else {
        self.reading = .failed
      }
      self.draw()
    }
  }

  private var output: String? {
    let text = (call.output ?? "").replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
    return text.isEmpty ? nil : text
  }

  private var spawnsAgent: Bool { line.category == .subagent }

  private func draw() {
    stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    if !call.searchResults.isEmpty { stack.addArrangedSubview(searchResults()) }
    if let tasks = ChatTasks(call) {
      let list = TaskListView(inset: 0)
      list.show(tasks, header: false)
      stack.addArrangedSubview(list)
    } else if spawnsAgent {
      if let prompt = call.subagentPrompt {
        section(String(localized: "chat.toolSheet.asked", defaultValue: "Asked"))
        prose(prompt, id: "asked")
      }
      if let answer = answer {
        section(String(localized: "chat.toolSheet.answer", defaultValue: "Answer"))
        prose(answer, id: "answer-\(reading)")
      }
    } else {
      if let command = line.command {
        section(String(localized: "chat.toolSheet.command", defaultValue: "Command"))
        code(CodeColors.render(command, language: line.commandLanguage))
      } else if line.category == .integration || line.category == .other, let arguments {
        code(CodeColors.render(arguments, language: "json"))
      }
      if let output {
        section(String(localized: "chat.toolSheet.output", defaultValue: "Output"))
        code(TerminalText.render(command: nil, output: String(output.prefix(Self.shownLimit))), terminal: true)
        if output.count > Self.shownLimit {
          button(String(localized: "session.nativeChatFullContent.showFullOutput", defaultValue: "Show full output")) { [weak self] in
            guard let self, let text = self.output else { return }
            self.navigationController?.pushViewController(OutputPageController(output: text, title: self.title), animated: true)
          }
        }
      }
    }
    notices()
    if let task { result(of: task) }
    drawActions()
  }

  private var answer: String? {
    let text = output.map(TranscriptItem.ToolCall.subagentReport) ?? ""
    return text.isEmpty ? nil : text
  }

  private var arguments: String? {
    guard let fields = call.input.objectValue, !fields.isEmpty else { return nil }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return (try? encoder.encode(call.input)).map { String(decoding: $0, as: UTF8.self) }
  }

  /// What of the output is missing, and why.
  private func notices() {
    switch reading {
    case .whole where call.outputTruncated:
      guard let total = call.outputBytes else { return }
      let shown = ByteCountFormatter.string(fromByteCount: Int64(call.output?.utf8.count ?? 0), countStyle: .file)
      note(
        String(
          format: String(localized: "session.nativeChatFullContent.partialOutput", defaultValue: "Showing %1$@ of %2$@."), shown,
          ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file)))
    case .failed:
      note(String(localized: "chat.toolSheet.headOnly", defaultValue: "Showing the start only. Reopen to load the rest."))
      button(String(localized: "session.nativeChatFullContent.loadOutputFailed", defaultValue: "Retry full output")) { [weak self] in self?.read() }
    default: break
    }
  }

  private func result(of task: ChatBackgroundRun) {
    guard task.sentence != nil || task.output != nil || task.outputFile != nil else { return }
    section(String(localized: "chat.toolSheet.taskResult", defaultValue: "Background task"))
    if let sentence = task.sentence { stack.addArrangedSubview(selectable(NSAttributedString(string: sentence, attributes: [.font: UIFont.systemFont(ofSize: 15), .foregroundColor: Palette.textPrimary]))) }
    if let output = task.output { code(TerminalText.render(command: nil, output: output), terminal: true) }
    if let file = task.outputFile {
      stack.addArrangedSubview(selectable(NSAttributedString(string: file, attributes: [.font: Typography.mono(12), .foregroundColor: Palette.textMuted])))
    }
  }

  // MARK: Pieces

  private func section(_ title: String) {
    let label = TextLabel(title, size: 13, color: Palette.textMuted)
    label.accessibilityTraits.insert(.header)
    if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(Spacing.lg, after: last) }
    stack.addArrangedSubview(label)
  }

  private func note(_ text: String) { stack.addArrangedSubview(TextLabel(text, size: 13, color: Palette.textMuted, lines: 0)) }

  private func button(_ title: String, action: @escaping () -> Void) {
    var configuration = UIButton.Configuration.plain()
    configuration.title = title
    configuration.baseForegroundColor = Palette.accentBlue
    configuration.contentInsets = .init(top: 6, leading: 0, bottom: 6, trailing: 0)
    configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
      var attributes = attributes
      attributes.font = UIFont.systemFont(ofSize: 14, weight: .medium)
      return attributes
    }
    let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
    button.contentHorizontalAlignment = .leading
    stack.addArrangedSubview(button)
  }

  private func selectable(_ text: NSAttributedString) -> UITextView {
    let view = UITextView()
    view.isEditable = false
    view.isScrollEnabled = false
    view.backgroundColor = .clear
    view.textContainer.lineFragmentPadding = 0
    view.textContainerInset = .zero
    view.attributedText = text
    return view
  }

  private func code(_ text: NSAttributedString, terminal: Bool = false) {
    let view = selectable(text)
    view.backgroundColor = terminal ? TerminalText.background : Palette.bgRaised
    view.textContainerInset = .init(top: 10, left: 12, bottom: 10, right: 12)
    view.layer.cornerRadius = Radius.surface
    view.layer.cornerCurve = .continuous
    if terminal { view.overrideUserInterfaceStyle = .dark }
    stack.addArrangedSubview(view)
  }

  private func prose(_ text: String, id: String) {
    let view = ChatAnswerMarkdownView()
    view.links = links.files
    view.onOpenURL = { [weak self] url in self?.leave { $0.openURL?(url) } }
    view.onOpenPath = { [weak self] path in self?.leave { $0.openFile?(path) } }
    let holder = ProseHolder(view)
    view.show(text, streaming: false, identity: id)
    view.onHeightChange = { [weak holder] in holder?.invalidateIntrinsicContentSize() }
    stack.addArrangedSubview(holder)
  }

  private func searchResults() -> UIView {
    let list = UIStackView()
    list.axis = .vertical
    list.spacing = 2
    for hit in call.searchResults {
      var configuration = UIButton.Configuration.plain()
      configuration.title = hit.title
      configuration.subtitle = hit.title == hit.url.absoluteString ? nil : hit.url.absoluteString
      configuration.titleLineBreakMode = .byTruncatingTail
      configuration.subtitleLineBreakMode = .byTruncatingTail
      configuration.baseForegroundColor = Palette.accentBlue
      configuration.contentInsets = .init(top: 6, leading: 0, bottom: 6, trailing: 0)
      let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.leave { $0.openURL?(hit.url) } })
      button.contentHorizontalAlignment = .leading
      button.accessibilityTraits = .link
      list.addArrangedSubview(button)
    }
    return list
  }

  /// Closes the page, then opens what it pointed at.
  private func leave(_ open: @escaping (Links) -> Void) {
    let links = links
    dismiss(animated: true) { open(links) }
  }

  // MARK: Actions

  private func drawActions() {
    var items: [UIBarButtonItem] = []
    // A file step's page only opens the file.
    let file = line.filePath.flatMap { path in links.openFile == nil ? nil : path }
    if file == nil {
      if let command = line.writtenCommand ?? line.command {
        items.append(CopyBarButton(title: String(localized: "chat.toolSheet.copyCommand", defaultValue: "Copy command")) { command })
      }
      if let text = spawnsAgent ? answer ?? task?.output : output {
        let copy = CopyBarButton(
          title: spawnsAgent
            ? String(localized: "chat.toolSheet.copyAnswer", defaultValue: "Copy answer")
            : String(localized: "chat.toolSheet.copyOutput", defaultValue: "Copy output")
        ) { text }
        copy.isEnabled = reading != .loading
        items.append(copy)
      }
    }
    if let file {
      let open = UIBarButtonItem(
        title: String(localized: "chat.toolSheet.openFile", defaultValue: "Open file"),
        primaryAction: UIAction { [weak self] _ in self?.leave { $0.openFile?(file) } })
      open.style = .prominent
      items.append(open)
    }
    toolbarItems = items.flatMap { [UIBarButtonItem.flexibleSpace(), $0] } + (items.isEmpty ? [] : [.flexibleSpace()])
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    navigationController?.setToolbarHidden(toolbarItems?.isEmpty ?? true, animated: animated)
  }
}

/// Markdown in a stack: as wide as the stack, as tall as it says it is.
final class ProseHolder: UIView {
  private let prose: ChatAnswerMarkdownView

  init(_ prose: ChatAnswerMarkdownView) {
    self.prose = prose
    super.init(frame: .zero)
    prose.translatesAutoresizingMaskIntoConstraints = false
    addSubview(prose)
    prose.pin(to: self)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    prose.setWidth(bounds.width)
    super.layoutSubviews()
  }
}

/// Copies, and says so on itself for a moment.
final class CopyBarButton: UIBarButtonItem {
  private var settle: Task<Void, Never>?

  convenience init(title: String, text: @escaping () -> String) {
    self.init(title: title, image: nil, target: nil, action: nil)
    primaryAction = UIAction(title: title) { [weak self] _ in
      UIPasteboard.general.string = text()
      UINotificationFeedbackGenerator().notificationOccurred(.success)
      guard let self else { return }
      self.title = String(localized: "common.copied", defaultValue: "Copied")
      self.settle?.cancel()
      self.settle = Task { [weak self] in
        try? await Task.sleep(for: .seconds(1.6))
        guard !Task.isCancelled else { return }
        self?.title = title
      }
    }
  }
}

/// A long output on a page of its own.
final class OutputPageController: UIViewController {
  private let output: String

  init(output: String, title: String?) {
    self.output = output
    super.init(nibName: nil, bundle: nil)
    self.title = title
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func loadView() {
    let text = UITextView()
    text.isEditable = false
    text.alwaysBounceVertical = true
    text.backgroundColor = TerminalText.background
    text.overrideUserInterfaceStyle = .dark
    text.textContainerInset = UIEdgeInsets(top: Spacing.md, left: Spacing.md, bottom: Spacing.xl, right: Spacing.md)
    text.attributedText = TerminalText.render(command: nil, output: output)
    view = text
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    toolbarItems = [
      .flexibleSpace(), CopyBarButton(title: String(localized: "chat.toolSheet.copyOutput", defaultValue: "Copy output")) { [output] in output },
      .flexibleSpace(),
    ]
    navigationController?.setToolbarHidden(false, animated: animated)
  }
}

/// A file's changes, one edit after another: numbers where they are known, the words that differ marked
/// (MobileNativeChatDiffCard.tsx).
final class ChatDiffController: UITableViewController {
  private let path: String
  private let deleted: Bool
  private var edits: [ChatEdit.File]
  private let load: (() async -> [ChatEdit.File]?)?
  private let openFile: ((String) -> Void)?
  private var rows: [(kind: ChatEdit.Line.Kind, number: Int?, text: NSAttributedString)] = []
  private var numberWidth = 0

  init(path: String, edits: [ChatEdit.File], openFile: ((String) -> Void)?, load: (() async -> [ChatEdit.File]?)? = nil) {
    self.path = path
    self.edits = edits
    self.openFile = openFile
    self.load = load
    deleted = edits.last?.change == .deleted
    super.init(style: .plain)
    title = edits.count == 1 ? ToolStepWords.sentence(edits[0]) : (path as NSString).lastPathComponent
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
    tableView.backgroundColor = Palette.editorSurface
    tableView.separatorStyle = .none
    tableView.estimatedRowHeight = 18
    tableView.register(DiffLineCell.self, forCellReuseIdentifier: DiffLineCell.reuseIdentifier)
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    var items: [UIBarButtonItem] = [
      .flexibleSpace(),
      CopyBarButton(title: String(localized: "chat.diffCard.copyDiff", defaultValue: "Copy diff")) { [weak self] in
        self?.edits.map(\.patchText).joined(separator: "\n") ?? ""
      }, .flexibleSpace(),
    ]
    if !deleted, let openFile {
      let open = UIBarButtonItem(
        title: String(localized: "chat.toolSheet.openFile", defaultValue: "Open file"),
        primaryAction: UIAction { [weak self, path] _ in self?.dismiss(animated: true) { openFile(path) } })
      open.style = .prominent
      items += [open, .flexibleSpace()]
    }
    toolbarItems = items
    draw()
    if let load, edits.contains(where: \.truncated) {
      Task { [weak self] in
        guard let whole = await load(), let self else { return }
        self.edits = whole
        self.draw()
      }
    }
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    navigationController?.setToolbarHidden(false, animated: false)
  }

  private func draw() {
    let folder = (path as NSString).deletingLastPathComponent
    navigationItem.subtitle = [
      DiffCountsLabel.words(edits.reduce(0) { $0 + $1.added }, edits.reduce(0) { $0 + $1.removed }),
      edits.contains(where: \.truncated) ? String(localized: "chat.diffCard.diffTruncated", defaultValue: "Diff truncated") : "", folder,
    ].filter { !$0.isEmpty }.joined(separator: " · ")
    let language = FileMarkdownView.language(for: path)
    rows = []
    for edit in edits {
      if !rows.isEmpty { rows.append((.gap, nil, NSAttributedString())) }
      let changed = ChatEdit.changedWords(edit.lines)
      let lines = edit.lines.map { $0.text.replacingOccurrences(of: "\t", with: "    ") }
      let colored = CodeColors.render(lines.joined(separator: "\n"), language: language)
      var at = 0
      for (index, line) in edit.lines.enumerated() {
        let length = (lines[index] as NSString).length
        let text = NSMutableAttributedString(attributedString: colored.attributedSubstring(from: NSRange(location: at, length: length)))
        at += length + 1
        // A tab grew into four spaces, which would move the marks: such a line shows none.
        if let marks = changed[index], lines[index] == line.text {
          for mark in marks {
            let start = line.text.index(line.text.startIndex, offsetBy: mark.lowerBound)
            let end = line.text.index(line.text.startIndex, offsetBy: mark.upperBound)
            text.addAttribute(
              .backgroundColor, value: line.kind == .added ? Palette.diffAddedGutter : Palette.diffDeletedGutter,
              range: NSRange(start..<end, in: line.text))
          }
        }
        rows.append((line.kind, line.number, text))
      }
    }
    let widest = rows.compactMap(\.number).max()
    numberWidth = widest.map { max(3, String($0).count + 1) } ?? 0
    tableView.reloadData()
  }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: DiffLineCell.reuseIdentifier, for: indexPath) as! DiffLineCell
    let row = rows[indexPath.row]
    cell.configure(row.kind, number: row.number, text: row.text, numberWidth: numberWidth)
    return cell
  }
}
