import OrcaCore
import UIKit

/// What the agent, a worker or a paired computer asks, on the composer until it is answered: an approval with its
/// buttons, or questions a page at a time. It folds to one line, so the chat can be read before answering.
struct ChatPrompt: Equatable {
  enum Kind: Equatable {
    case approval(TranscriptItem.Prompt)
    case questions([TranscriptItem.Question])
  }

  var id: String
  var kind: Kind
  var title: String
  /// Who asks, when it isn't this chat's own agent.
  var asker: String?
  /// The agent that hears what to do instead.
  var agentName: String
  var position = 1
  var total = 1
  /// Taking the request away without an answer: what the button says.
  var cancel: String?
  /// A question that holds nothing up: it can be left for later.
  var isOptional = false
  var takesFiles = false
  /// Turning it down can carry words.
  var takesWords = true
  /// Said under the request.
  var note: String?
  /// When the asking agent decides by itself.
  var expiresAt: Date?
  /// The worker that asks, to look at before answering.
  var worker: String?
  /// It can only be answered on the agent's own screen; `explained` says why.
  enum InTerminal { case no, only, explained }
  var inTerminal = InTerminal.no
  /// It can be put aside for the composer.
  var folds = true
}

final class ChatPromptCard: ChatTrayCard {
  enum Response {
    /// An option, and the words that tell the agent what to do instead.
    case option(String, words: String?)
    case answers([TranscriptItem.Answer])
    case cancel
    case skip
    /// To the agent's own screen.
    case terminal
  }

  /// Returns why it wasn't taken; nil once it was.
  var onRespond: ((ChatPrompt, Response) async -> String?)?
  var onOpenURL: ((URL) -> Void)?
  var onOpenWorker: ((ChatPrompt) -> Void)?
  /// Picks a file for the words of a question: uploads it and returns its host path and name.
  var onAttach: ((_ from: UIView) async -> [(path: String, name: String)])?
  var onChange: (() -> Void)?

  private(set) var prompt: ChatPrompt?
  private var answers = PromptAnswers()
  private var fileNames: [String: String] = [:]
  private var page = 0
  private var isFolded = false
  private var isExpanded = false
  private var isSending = false
  private var openedPage = false
  private var words = ""

  private let titleLabel = TextLabel(size: 15, weight: .semibold, lines: 2)
  private let askerLabel = TextLabel(size: 12, color: Palette.textMuted)
  private let place = TextLabel(size: 12, color: Palette.textMuted, tabular: true)
  private let fold = UIButton(configuration: .plain())
  private let scroll = UIScrollView()
  private let body = UIStackView()
  private let footer = UIStackView()
  private let failure = TextLabel(size: 13, color: Palette.statusRed, lines: 0)
  private let wordsField = OutlinedField(multiline: true, fontSize: 15, minHeight: 40)
  private var bodyLimit: NSLayoutConstraint!
  private weak var otherField: UITextView?

  /// The most the request itself may take; the buttons stay on screen under it.
  var maxBodyHeight: CGFloat = 260 {
    didSet { if maxBodyHeight != oldValue { bodyLimit.constant = maxBodyHeight } }
  }

  init() {
    super.init(insets: .init(top: Spacing.sm, left: Spacing.lg, bottom: Spacing.md, right: Spacing.lg))
    fold.configuration?.baseForegroundColor = Palette.textSecondary
    fold.configuration?.contentInsets = .init(top: 8, leading: 8, bottom: 8, trailing: 0)
    fold.addAction(UIAction { [weak self] _ in self?.toggleFold() }, for: .primaryActionTriggered)
    let icon = LucideView(.messageSquareMore, size: 17, strokeWidth: 2, color: Palette.agentQuestion)
    let names = UIStackView(arrangedSubviews: [askerLabel, titleLabel])
    names.axis = .vertical
    names.isUserInteractionEnabled = true
    names.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(headerTapped)))
    let header = UIStackView(arrangedSubviews: [icon, names, place, fold])
    header.alignment = .center
    header.spacing = Spacing.sm
    // On a wide card the spare room goes to the words, or the arrow is stretched and drifts off the edge.
    for view in [place, fold] { view.setContentHuggingPriority(.required, for: .horizontal) }
    names.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    header.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true

    body.axis = .vertical
    body.spacing = Spacing.sm
    body.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(body)
    scroll.keyboardDismissMode = .interactive
    scroll.contentInsetAdjustmentBehavior = .never
    let fits = scroll.heightAnchor.constraint(equalTo: body.heightAnchor)
    // Under the words' own, or a body taller than the limit is squeezed instead of scrolled.
    fits.priority = .defaultHigh - 1
    bodyLimit = scroll.heightAnchor.constraint(lessThanOrEqualToConstant: maxBodyHeight)
    NSLayoutConstraint.activate([
      body.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
      body.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
      body.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
      body.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
      body.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
      fits, bodyLimit,
    ])
    footer.axis = .vertical
    footer.spacing = Spacing.sm
    wordsField.textView.isScrollEnabled = false
    wordsField.onChange = { [weak self] text in
      self?.words = text
      self?.updateWordsButton()
    }
    [header, scroll, failure, footer].forEach(content.addArrangedSubview)
    failure.isHidden = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ next: ChatPrompt?) {
    guard next != prompt else { return }
    let isSame = next?.id == prompt?.id && next?.kind == prompt?.kind
    prompt = next
    isHidden = next == nil
    guard let next else {
      endEditing(true)
      return
    }
    if !isSame {
      if case .questions(let questions) = next.kind { answers = PromptAnswers(questions) } else { answers = PromptAnswers() }
      fileNames = [:]
      page = 0
      isFolded = false
      isExpanded = false
      isSending = false
      openedPage = false
      words = ""
      wordsField.text = ""
      failure.isHidden = true
      UINotificationFeedbackGenerator().notificationOccurred(.warning)
      UIAccessibility.post(notification: .layoutChanged, argument: titleLabel)
    }
    draw()
  }

  /// Opened from its row in the chat.
  func unfold() {
    guard isFolded else { return }
    toggleFold()
  }

  @objc private func headerTapped() { toggleFold() }

  private func toggleFold() {
    guard prompt?.folds != false else { return }
    Haptics.select()
    isFolded.toggle()
    if isFolded { endEditing(true) }
    draw()
  }

  // MARK: Drawing

  private func draw() {
    guard let prompt else { return }
    titleLabel.text = prompt.title
    titleLabel.numberOfLines = isFolded ? 1 : 3
    askerLabel.text = prompt.asker.map {
      String(format: String(localized: "chat.promptCard.asks", defaultValue: "%1$@ asks"), $0)
    }
    askerLabel.isHidden = prompt.asker == nil
    place.text = prompt.total > 1
      ? String(format: String(localized: "chat.promptCard.queue", defaultValue: "%1$@ of %2$@"), "\(prompt.position)", "\(prompt.total)") : nil
    place.isHidden = prompt.total < 2
    fold.configuration?.image = (isFolded ? Lucide.chevronUp : .chevronDown).image(size: 18, strokeWidth: 2)
    fold.isHidden = !prompt.folds
    fold.accessibilityLabel =
      isFolded ? String(localized: "chat.promptStrip.expand", defaultValue: "Expand") : String(localized: "chat.promptCard.collapse", defaultValue: "Collapse")
    scroll.isHidden = isFolded
    footer.isHidden = isFolded
    if isFolded { failure.isHidden = true }
    guard !isFolded else {
      onChange?()
      return
    }
    body.arrangedSubviews.forEach { $0.removeFromSuperview() }
    footer.arrangedSubviews.forEach { $0.removeFromSuperview() }
    switch prompt.kind {
    case .approval(let approval): draw(approval, prompt)
    case .questions(let questions): draw(questions, prompt)
    }
    scroll.isHidden = body.arrangedSubviews.isEmpty
    onChange?()
  }

  private func note(_ text: String, lines: Int = 0, color: UIColor = Palette.textSecondary) {
    let label = TextLabel(text, size: Typography.bodySize, color: color, lineHeight: 20, lines: lines)
    body.addArrangedSubview(label)
  }

  private func code(_ text: String, lines: Int) {
    let label = TextLabel(size: 13, lines: lines)
    label.font = Typography.mono(13)
    label.text = text
    label.lineBreakMode = .byTruncatingTail
    let box = UIView()
    box.backgroundColor = Palette.translucentFill
    box.layer.cornerRadius = Radius.control
    box.layer.cornerCurve = .continuous
    box.addSubview(label)
    label.pin(to: box, insets: .init(top: 8, left: 10, bottom: 8, right: 10))
    body.addArrangedSubview(box)
  }

  private func draw(_ approval: TranscriptItem.Prompt, _ prompt: ChatPrompt) {
    if let path = approval.blockedPath {
      note(String(localized: "chat.permission.needsAccessTo", defaultValue: "Needs access to: ") + path, color: Palette.textPrimary)
    }
    if let explanation = approval.explanation, !explanation.isEmpty { note(Self.localized(explanation: explanation, of: approval)) }
    var folds = false
    if let command = approval.command {
      code(isExpanded ? command.command : command.preview, lines: isExpanded ? 0 : 3)
      folds = command.isLong || command.command.split(separator: "\n").count > 3 || command.command.count > 120
      if let rest = command.otherArguments {
        // What runs outside the sandbox is said without being asked.
        if isExpanded || command.leavesSandbox { code(rest, lines: isExpanded ? 0 : 3) }
        folds = true
      }
    } else if case .plan(let text, let file) = approval.subject {
      let prose = ChatAnswerMarkdownView()
      prose.onOpenURL = { [weak self] url in self?.onOpenURL?(url) }
      let holder = ProseHolder(prose)
      prose.show(text, streaming: false, identity: prompt.id)
      prose.onHeightChange = { [weak self, weak holder] in
        holder?.invalidateIntrinsicContentSize()
        self?.onChange?()
      }
      body.addArrangedSubview(holder)
      if let file {
        note(String(format: String(localized: "chat.permission.planFile", defaultValue: "Plan file: %1$@"), file), color: Palette.textMuted)
      }
    } else if case .url(let address) = approval.subject {
      note(URL(string: address)?.host ?? address, color: Palette.textPrimary)
      note(address, lines: isExpanded ? 0 : 2, color: Palette.textMuted)
      if openedPage {
        note(String(localized: "chat.urlRequest.opened", defaultValue: "Opened the sign-in page in your browser."))
      }
    } else if let detail = approval.detail, !detail.isEmpty, detail != approval.explanation {
      code(detail, lines: isExpanded ? 0 : 6)
      folds = detail.count > 240 || detail.split(separator: "\n").count > 6
    }
    if let reason = approval.reason, !reason.isEmpty {
      note(String(localized: "chat.permission.reason", defaultValue: "Reason: ") + reason, lines: isExpanded ? 0 : 2)
      folds = folds || reason.count > 90
    }
    if folds {
      let title = isExpanded
        ? String(localized: "chat.permission.showLess", defaultValue: "Less") : String(localized: "chat.permission.showAll", defaultValue: "Show all")
      let toggle = Self.button(title, style: .plain) { [weak self] in
        self?.isExpanded.toggle()
        self?.draw()
      }
      toggle.contentHorizontalAlignment = .leading
      body.addArrangedSubview(toggle)
    }
    if let words = prompt.note { note(words, color: Palette.textMuted) }
    if let expiresAt = prompt.expiresAt { body.addArrangedSubview(CountdownLabel(until: expiresAt)) }
    if prompt.worker != nil {
      let open = Self.button(String(localized: "chat.workerApproval.openWorker", defaultValue: "Open worker"), style: .plain) { [weak self] in
        self?.onOpenWorker?(prompt)
      }
      open.contentHorizontalAlignment = .leading
      body.addArrangedSubview(open)
    }
    if prompt.inTerminal != .no { drawTerminal(prompt) } else { drawChoices(approval, prompt) }
  }

  private func drawTerminal(_ prompt: ChatPrompt) {
    if prompt.inTerminal == .explained {
      note(String(localized: "chat.promptCard.terminalExplanation", defaultValue: "Answer this OMP question in the terminal."), color: Palette.textMuted)
    }
    footer.addArrangedSubview(
      Self.button(String(localized: "chat.promptCard.answerInTerminal", defaultValue: "Answer in terminal"), style: .prominent) { [weak self] in
        self?.respond(.terminal)
      })
  }

  /// Every question at once, with nothing to pick.
  private func list(_ questions: [TranscriptItem.Question]) {
    for question in questions {
      note(question.text, color: Palette.textPrimary)
      for option in question.options {
        let recommended = option.isRecommended ? "  " + String(localized: "chat.ask.recommended", defaultValue: "Recommended") : ""
        note(["•  " + option.bareLabel + recommended, option.description].compactMap { $0 }.joined(separator: "\n"))
      }
    }
  }

  private func drawChoices(_ approval: TranscriptItem.Prompt, _ prompt: ChatPrompt) {
    switch approval.subject {
    case .newer:
      note(
        String(localized: "chat.permission.newerVersionRequired", defaultValue: "This request needs a newer version of Orca."),
        color: Palette.statusAmber)
      addCancel(prompt)
      return
    case .url(let address):
      drawSignIn(address, approval, prompt)
      return
    default: break
    }
    if prompt.takesWords, let decline = approval.declineOption {
      let isPlan = if case .plan = approval.subject { true } else { false }
      wordsField.placeholder = String(
        format: isPlan
          ? String(localized: "chat.permission.declineWordsPlan", defaultValue: "Or tell %1$@ what to change…")
          : String(localized: "chat.permission.declineWords", defaultValue: "Tell %1$@ instead…"), prompt.agentName)
      wordsField.textView.accessibilityLabel = String(
        format: isPlan
          ? String(localized: "chat.permission.declineWordsPlanLabel", defaultValue: "Keep planning and tell %1$@ what to change")
          : String(localized: "chat.permission.declineWordsLabel", defaultValue: "Deny and tell %1$@ what to do instead"), prompt.agentName)
      wordsField.isEnabled = !isSending
      footer.addArrangedSubview(wordsField)
      let send = Self.button(
        isPlan
          ? String(localized: "chat.permission.sendAndKeepPlanning", defaultValue: "Send and keep planning")
          : String(localized: "chat.permission.denyAndSend", defaultValue: "Deny and send"), style: .prominent
      ) { [weak self] in
        guard let self else { return }
        self.respond(.option(decline.id, words: self.words))
      }
      send.isEnabled = !isSending
      send.isHidden = !hasWords
      wordsButton = send
      footer.addArrangedSubview(send)
    }
    let choices = UIStackView()
    choices.spacing = Spacing.sm
    switch approval.layout {
    case .paired(let allow, let session, let deny, let stop):
      let no = option(deny, style: .glass)
      let yes = option(allow, style: .prominent)
      let more = UIButton(configuration: .glass())
      more.configuration?.image = Lucide.ellipsis.image(size: 18, strokeWidth: 2)
      more.configuration?.baseForegroundColor = Palette.textPrimary
      more.accessibilityLabel = String(localized: "chat.message.moreActions", defaultValue: "More actions")
      more.isEnabled = !isSending
      more.showsMenuAsPrimaryAction = true
      more.preferredMenuElementOrder = .fixed
      var actions = [
        UIAction(
          title: String(localized: "chat.permission.allowForSession", defaultValue: "Allow for session"),
          image: Lucide.shieldCheck.image(size: 18)
        ) { [weak self] _ in self?.respond(.option(session.id, words: nil)) }
      ]
      if stop != nil || prompt.cancel != nil {
        actions.append(
          UIAction(
            title: stop == nil ? prompt.cancel ?? "" : String(localized: "chat.permission.denyAndStop", defaultValue: "Deny and stop"),
            image: Lucide.circleX.image(size: 18), attributes: .destructive
          ) { [weak self] _ in self?.respond(stop.map { .option($0.id, words: nil) } ?? .cancel) })
      }
      more.menu = UIMenu(children: actions)
      more.widthAnchor.constraint(equalToConstant: 48).isActive = true
      [no, yes, more].forEach(choices.addArrangedSubview)
      no.widthAnchor.constraint(equalTo: yes.widthAnchor).isActive = true
      footer.addArrangedSubview(choices)
    case .stacked(let options, let primary):
      choices.axis = .vertical
      for each in options { choices.addArrangedSubview(option(each, style: each.id == primary ? .prominent : .glass)) }
      footer.addArrangedSubview(choices)
      if !options.contains(where: { $0.intent == nil && $0.id == "cancel" }) { addCancel(prompt) }
    }
  }

  private weak var wordsButton: UIButton?
  private var hasWords: Bool { !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  private func updateWordsButton() {
    guard wordsButton?.isHidden == hasWords else { return }
    wordsButton?.isHidden = !hasWords
    onChange?()
  }

  private func drawSignIn(_ address: String, _ approval: TranscriptItem.Prompt, _ prompt: ChatPrompt) {
    let url = URL(string: address).flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
    let open = Self.button(
      openedPage
        ? String(localized: "chat.urlRequest.openAgain", defaultValue: "Open again")
        : String(localized: "chat.urlRequest.open", defaultValue: "Open sign-in page"), style: .prominent
    ) { [weak self] in
      guard let self, let url else { return }
      // Signing in belongs to the browser that holds the person's accounts.
      UIApplication.shared.open(url)
      let first = !self.openedPage
      self.openedPage = true
      if first, let id = approval.options.first(where: { $0.id == "open" || $0.intent == "allow_once" })?.id {
        self.respond(.option(id, words: nil))
      } else {
        self.draw()
      }
    }
    open.isEnabled = url != nil && !isSending
    footer.addArrangedSubview(open)
    if let decline = approval.options.first(where: { $0.id == "decline" || $0.isRejection }) {
      let button = Self.button(String(localized: "chat.urlRequest.decline", defaultValue: "Decline"), style: .glass) { [weak self] in
        self?.respond(.option(decline.id, words: nil))
      }
      button.isEnabled = !isSending
      footer.addArrangedSubview(button)
    }
  }

  private func option(_ option: TranscriptItem.PromptOption, style: ButtonStyle) -> UIButton {
    let button = Self.button(Self.localized(option: option), style: style, subtitle: option.description) { [weak self] in
      self?.respond(.option(option.id, words: nil))
    }
    button.isEnabled = !isSending
    return button
  }

  private func addCancel(_ prompt: ChatPrompt) {
    guard let cancel = prompt.cancel else { return }
    let button = Self.button(cancel, style: .plain) { [weak self] in self?.respond(.cancel) }
    button.isEnabled = !isSending
    footer.addArrangedSubview(button)
  }

  // MARK: Questions

  private func draw(_ questions: [TranscriptItem.Question], _ prompt: ChatPrompt) {
    guard questions.indices.contains(page) else { return }
    guard prompt.inTerminal == .no else {
      list(questions)
      drawTerminal(prompt)
      return
    }
    let question = questions[page]
    if questions.count > 1 || question.header != nil {
      let step = String(format: String(localized: "chat.ask.step", defaultValue: "Step %1$@"), "\(page + 1)/\(questions.count)")
      let heading = [questions.count > 1 ? step : nil, question.header].compactMap { $0 }.joined(separator: " · ")
      body.addArrangedSubview(TextLabel(heading, size: 12, color: Palette.textMuted))
    }
    if questions.count > 1 || question.text != prompt.title { note(question.text, color: Palette.textPrimary) }
    for option in question.options { body.addArrangedSubview(row(option, in: question)) }
    otherField = nil
    if let free = question.freeText {
      let field = OutlinedField(multiline: true, fontSize: 15, minHeight: 40)
      field.placeholder =
        free.placeholder
        ?? (question.options.isEmpty
          ? String(localized: "chat.ask.answerPlaceholder", defaultValue: "Type your answer")
          : String(localized: "chat.ask.other", defaultValue: "Other…"))
      field.textView.isScrollEnabled = false
      field.text = answers.typed[question.id] ?? ""
      field.isEnabled = !isSending
      field.onChange = { [weak self] text in
        guard let self else { return }
        let hadPick = !(self.answers.picked[question.id] ?? []).isEmpty
        self.answers.type(text, in: question)
        if hadPick, !text.isEmpty { self.refreshOptions(of: question) }
        self.updateSubmit()
      }
      otherField = field.textView
      body.addArrangedSubview(field)
      if prompt.takesFiles, !free.isTyped { drawFiles(question) }
    }
    drawSteps(questions, prompt)
  }

  private var optionRows: [(id: String, row: PromptOptionRow)] = []

  private func row(_ option: TranscriptItem.PromptOption, in question: TranscriptItem.Question) -> UIView {
    let row = PromptOptionRow(option, multiple: question.multiSelect)
    if option.id == question.options.first?.id { optionRows = [] }
    optionRows.append((option.id, row))
    row.isEnabled = !isSending
    row.isPicked = (answers.picked[question.id] ?? []).contains(option.id)
    row.onPress = { [weak self] in
      guard let self, !self.isSending else { return }
      Haptics.select()
      self.answers.toggle(option.id, in: question)
      self.otherField?.text = ""
      self.refreshOptions(of: question)
      self.updateSubmit()
      // A single choice turns the page by itself; the last one waits for Send.
      if !question.multiSelect, option.preview == nil, case .questions(let all)? = self.prompt?.kind, self.page < all.count - 1 {
        let page = self.page
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
          guard let self, self.page == page, !self.isSending else { return }
          self.turn(to: page + 1)
        }
      }
    }
    return row
  }

  private func refreshOptions(of question: TranscriptItem.Question) {
    for (id, row) in optionRows { row.isPicked = (answers.picked[question.id] ?? []).contains(id) }
  }

  private func drawFiles(_ question: TranscriptItem.Question) {
    let names = (answers.files[question.id] ?? []).map { fileNames[$0] ?? ($0 as NSString).lastPathComponent }
    let title = names.isEmpty
      ? String(localized: "chat.ask.attach", defaultValue: "Attach files")
      : String(format: String(localized: "chat.receipt.attachedFiles", defaultValue: "Attached: %1$@"), names.joined(separator: ", "))
    let attach = Self.button(title, style: .plain) {}
    attach.configuration?.image = Lucide.paperclip.image(size: 15, strokeWidth: 2)
    attach.configuration?.imagePadding = 6
    attach.contentHorizontalAlignment = .leading
    attach.isEnabled = !isSending
    attach.addAction(
      UIAction { [weak self, weak attach] _ in
        guard let self, let attach, let id = self.prompt?.id else { return }
        Task {
          let picked = await self.onAttach?(attach) ?? []
          guard !picked.isEmpty, self.prompt?.id == id else { return }
          for file in picked { self.fileNames[file.path] = file.name }
          self.answers.files[question.id] = Array(((self.answers.files[question.id] ?? []) + picked.map(\.path)).prefix(10))
          self.draw()
        }
      }, for: .primaryActionTriggered)
    body.addArrangedSubview(attach)
  }

  private weak var submit: UIButton?

  private func drawSteps(_ questions: [TranscriptItem.Question], _ prompt: ChatPrompt) {
    let question = questions[page]
    let row = UIStackView()
    row.spacing = Spacing.sm
    row.distribution = .fillEqually
    if page > 0 {
      row.addArrangedSubview(
        Self.button(String(localized: "orcaios.chat.previous", defaultValue: "Previous"), style: .glass) { [weak self] in
          self?.turn(to: (self?.page ?? 1) - 1)
        })
    } else if prompt.isOptional {
      row.addArrangedSubview(
        Self.button(String(localized: "chat.ask.skip", defaultValue: "Skip"), style: .glass) { [weak self] in self?.respond(.skip) })
    } else if let cancel = prompt.cancel {
      row.addArrangedSubview(Self.button(cancel, style: .glass) { [weak self] in self?.respond(.cancel) })
    }
    if question.skippable, page < questions.count - 1 || questions.count > 1 {
      row.addArrangedSubview(
        Self.button(String(localized: "chat.ask.skip", defaultValue: "Skip"), style: .glass) { [weak self] in
          guard let self else { return }
          self.answers.clear(question)
          if self.page < questions.count - 1 { self.turn(to: self.page + 1) } else { self.sendAnswers() }
        })
    }
    let isLast = page == questions.count - 1
    let next = Self.button(
      isLast ? String(localized: "chat.ask.send", defaultValue: "Send") : String(localized: "chat.ask.next", defaultValue: "Next"),
      style: .prominent
    ) { [weak self] in
      guard let self else { return }
      if isLast { self.sendAnswers() } else { self.turn(to: self.page + 1) }
    }
    submit = next
    row.addArrangedSubview(next)
    for case let button as UIButton in row.arrangedSubviews { button.isEnabled = !isSending }
    footer.addArrangedSubview(row)
    updateSubmit()
  }

  private func updateSubmit() {
    guard case .questions(let questions)? = prompt?.kind, questions.indices.contains(page) else { return }
    let isLast = page == questions.count - 1
    let ready = isLast
      ? questions.allSatisfy { answers.isAnswered($0) || $0.skippable } && questions.contains(where: answers.isAnswered)
      : answers.isAnswered(questions[page])
    submit?.isEnabled = ready && !isSending
  }

  private func turn(to index: Int) {
    guard case .questions(let questions)? = prompt?.kind, questions.indices.contains(index) else { return }
    endEditing(true)
    page = index
    scroll.contentOffset = .zero
    draw()
  }

  private func sendAnswers() {
    guard case .questions(let questions)? = prompt?.kind else { return }
    respond(.answers(answers.complete(questions)))
  }

  // MARK: Answering

  private func respond(_ response: Response) {
    guard !isSending, let prompt else { return }
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    isSending = true
    failure.isHidden = true
    endEditing(true)
    draw()
    Task { [weak self] in
      let refusal = await self?.onRespond?(prompt, response)
      guard let self, self.prompt?.id == prompt.id else { return }
      self.isSending = false
      if let refusal {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        self.failure.text = refusal
        self.failure.isHidden = false
      }
      self.draw()
    }
  }

  // MARK: Pieces

  enum ButtonStyle { case prominent, glass, plain }

  static func button(_ title: String, style: ButtonStyle, subtitle: String? = nil, action: @escaping () -> Void) -> UIButton {
    var configuration: UIButton.Configuration =
      switch style {
      case .prominent: .prominentGlass()
      case .glass: .glass()
      case .plain: .plain()
      }
    configuration.attributedTitle = AttributedString(
      title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 15, weight: style == .plain ? .regular : .semibold)]))
    configuration.subtitle = subtitle
    configuration.titleAlignment = .center
    configuration.titleLineBreakMode = .byTruncatingTail
    configuration.baseForegroundColor = style == .prominent ? Palette.onAccent : style == .glass ? Palette.textPrimary : Palette.accentBlue
    if style == .prominent { configuration.baseBackgroundColor = Palette.accentBlue }
    if style == .plain { configuration.contentInsets = .init(top: 6, leading: 0, bottom: 6, trailing: 0) }
    let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
    button.heightAnchor.constraint(greaterThanOrEqualToConstant: style == .plain ? 32 : 44).isActive = true
    return button
  }

  /// Orca's own option words arrive in English; an agent's stay as it wrote them (native-chat-approval-journal-copy.ts).
  static func localized(option: TranscriptItem.PromptOption) -> String {
    switch (option.id, option.intent, option.label) {
    case ("allow", "allow_once", "Allow"), ("accept", "allow_once", "Allow"): String(localized: "chat.approval.allow", defaultValue: "Allow")
    case ("allowForSession", "allow_always", "Allow for this session"), ("acceptForSession", "allow_always", "Allow for this session"):
      String(localized: "chat.approval.allowForSession", defaultValue: "Allow for this session")
    case ("deny", "reject_once", "Deny"), ("decline", "reject_once", "Deny"), ("cancel", "reject_once", "Deny"):
      String(localized: "chat.approval.deny", defaultValue: "Deny")
    case ("allow", "allow_once", "Approve plan"): String(localized: "chat.approval.approvePlan", defaultValue: "Approve plan")
    case ("deny", "reject_once", "Keep planning"): String(localized: "chat.approval.keepPlanning", defaultValue: "Keep planning")
    case ("cancel", nil, "Stop"): String(localized: "chat.approval.stop", defaultValue: "Stop")
    case ("yes", "allow_once", "Yes"): String(localized: "chat.approval.yes", defaultValue: "Yes")
    case ("no", "reject_once", "No"): String(localized: "chat.approval.no", defaultValue: "No")
    default: option.label
    }
  }

  static func title(of prompt: TranscriptItem.Prompt) -> String {
    if case .url = prompt.subject { return String(localized: "chat.urlRequest.title", defaultValue: "Sign-in requested") }
    if let name = prompt.displayName, !name.isEmpty { return name }
    if prompt.command != nil { return String(localized: "chat.permission.runCommandTitle", defaultValue: "Run this command?") }
    if let tool = prompt.toolName, prompt.title == "Allow \(tool)?" {
      return String(format: String(localized: "chat.approval.title", defaultValue: "Allow %1$@?"), tool)
    }
    switch prompt.title {
    case "Review proposed plan": return String(localized: "chat.approval.planReviewTitle", defaultValue: "Review proposed plan")
    case "Apply file changes?": return String(localized: "chat.approval.applyFileChangesTitle", defaultValue: "Apply file changes?")
    case "Run a command?": return String(localized: "chat.approval.runCommandTitle", defaultValue: "Run a command?")
    case "Approve this action?": return String(localized: "chat.approval.approveActionTitle", defaultValue: "Approve this action?")
    case "Allow this tool call?": return String(localized: "chat.approval.allowToolCallTitle", defaultValue: "Allow this tool call?")
    default: return prompt.title
    }
  }

  static func localized(explanation: String, of prompt: TranscriptItem.Prompt) -> String {
    let access = "Write access: "
    guard prompt.title == "Apply file changes?", explanation.hasPrefix(access) else { return explanation }
    return String(
      format: String(localized: "chat.approval.writeAccess", defaultValue: "Write access: %1$@"), String(explanation.dropFirst(access.count)))
  }
}

/// One choice of a question: its mark, its words, and what picking it would look like.
final class PromptOptionRow: PressableControl {
  private let mark = LucideView(.circle, size: 18, strokeWidth: 2, color: Palette.textMuted)
  private let fill = UIView()
  private let multiple: Bool
  var isPicked = false { didSet { restyle() } }

  init(_ option: TranscriptItem.PromptOption, multiple: Bool) {
    self.multiple = multiple
    super.init(frame: .zero)
    fill.isUserInteractionEnabled = false
    fill.layer.cornerRadius = Radius.control
    fill.layer.cornerCurve = .continuous
    addSubview(fill)
    fill.pin(to: self)
    let title = TextLabel(option.bareLabel, size: 15, weight: .medium, lines: 0)
    let heading = UIStackView(arrangedSubviews: [title])
    heading.spacing = Spacing.sm
    heading.alignment = .firstBaseline
    if option.isRecommended {
      let badge = TextLabel(
        String(localized: "chat.ask.recommended", defaultValue: "Recommended"), size: 12, weight: .medium, color: Palette.statusGreen)
      badge.setContentCompressionResistancePriority(.required, for: .horizontal)
      heading.addArrangedSubview(badge)
      heading.addArrangedSubview(UIView())
    }
    let column = UIStackView(arrangedSubviews: [heading])
    column.axis = .vertical
    column.spacing = 2
    if let description = option.description, !description.isEmpty {
      column.addArrangedSubview(TextLabel(description, size: 13, color: Palette.textSecondary, lines: 0))
    }
    if let preview = option.preview {
      let text = TextLabel(size: 12, lines: 8)
      text.font = Typography.mono(12)
      text.text = preview
      column.setCustomSpacing(6, after: column.arrangedSubviews.last ?? heading)
      column.addArrangedSubview(text)
    }
    let row = UIStackView(arrangedSubviews: [mark, column])
    row.spacing = Spacing.sm + 2
    row.alignment = .top
    row.isUserInteractionEnabled = false
    addSubview(row)
    row.pin(to: self, insets: .init(top: 10, left: 12, bottom: 10, right: 12))
    isAccessibilityElement = true
    accessibilityLabel = [option.bareLabel, option.description].compactMap { $0 }.joined(separator: ", ")
    onPressedChange = { [weak self] pressed in self?.animatePress(pressed, opacity: 0.7) }
    restyle()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func restyle() {
    mark.icon = isPicked ? (multiple ? .squareCheck : .circleCheck) : (multiple ? .square : .circle)
    mark.color = isPicked ? Palette.accentBlue : Palette.textMuted
    fill.backgroundColor = isPicked ? Palette.accentBlue.withAlphaComponent(0.14) : Palette.translucentFill
    accessibilityTraits = isPicked ? [.button, .selected] : .button
  }
}

/// How long until the agent turns a request down by itself.
private final class CountdownLabel: UIView {
  private let label = TextLabel(size: 13, color: Palette.textSecondary, lines: 0, tabular: true)
  private let end: Date
  private var clock: Timer?

  init(until end: Date) {
    self.end = end
    super.init(frame: .zero)
    addSubview(label)
    label.pin(to: self)
    tick()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    clock?.invalidate()
    clock = window == nil ? nil : Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
  }

  private func tick() {
    let left = max(0, Int(end.timeIntervalSinceNow.rounded(.up)))
    label.text = String(
      format: String(
        localized: "chat.workerApproval.countdown", defaultValue: "Claude denies it on its own in %1$@ if nobody answers."),
      String(format: "%d:%02d", left / 60, left % 60))
  }
}
