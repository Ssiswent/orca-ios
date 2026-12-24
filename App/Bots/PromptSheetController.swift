import OrcaCore
import UIKit

/// A question or approval: a half-height glass sheet that opens on its own when one
/// arrives, one question a page with its choices as glass buttons, single or multiple choice, its own words
/// when the question takes them (they replace the choices), Previous and Next, and Submit once every
/// question that needs an answer has one. Closing never answers; the transcript keeps a line to reopen it.
final class PromptSheetController: UIViewController, UITextViewDelegate {
  enum Response {
    case option(String)
    case answers([TranscriptItem.Answer])
  }

  private let item: TranscriptItem
  private let prompt: TranscriptItem.Prompt
  private let onAnswer: (Response) async -> String?
  /// The pages: the structured questions, or one made of the prompt itself.
  private let questions: [TranscriptItem.Question]
  private let structured: Bool
  private var page = 0
  private var picked: [String: [String]] = [:]
  private var typed: [String: String] = [:]
  private var submitting = false

  private let scroll = UIScrollView()
  private let stack = UIStackView()
  private let error = TextLabel(size: 14, color: Palette.statusRed, lines: 0)
  private var previousButton: UIBarButtonItem!
  private var nextButton: UIBarButtonItem!

  init?(item: TranscriptItem, onAnswer: @escaping (Response) async -> String?) {
    switch item.body {
    case .approval(let prompt), .question(let prompt): self.prompt = prompt
    default: return nil
    }
    self.item = item
    self.onAnswer = onAnswer
    structured = !prompt.questions.isEmpty
    questions =
      structured
      ? prompt.questions
      : [.init(id: "", text: prompt.title, header: nil, multiSelect: false, options: prompt.options, freeText: nil, skippable: false)]
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  var isApproval: Bool { if case .approval = item.body { true } else { false } }

  static func sheet(item: TranscriptItem, onAnswer: @escaping (Response) async -> String?) -> UIViewController? {
    guard let controller = PromptSheetController(item: item, onAnswer: onAnswer) else { return nil }
    let navigation = UINavigationController(rootViewController: controller)
    if let sheet = navigation.sheetPresentationController {
      // Half height on the system's glass sheet; drag up for long prompts.
      sheet.detents = [.medium(), .large()]
      sheet.prefersGrabberVisible = true
      sheet.prefersScrollingExpandsWhenScrolledToEdge = true
    }
    return navigation
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    // Clear, so the sheet's own Liquid Glass shows through.
    view.backgroundColor = .clear
    navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
      self?.dismiss(animated: true)
    })
    let submit = UIBarButtonItem(
      title: String(localized: "orcaios.chat.submit", defaultValue: "Submit"), style: .prominent, target: nil, action: nil)
    submit.primaryAction = UIAction(title: submit.title ?? "") { [weak self] _ in self?.submit() }
    navigationItem.rightBarButtonItem = submit
    previousButton = UIBarButtonItem(
      title: String(localized: "orcaios.chat.previous", defaultValue: "Previous"),
      primaryAction: UIAction { [weak self] _ in self?.turn(to: (self?.page ?? 1) - 1) })
    nextButton = UIBarButtonItem(
      title: String(localized: "orcaios.chat.next", defaultValue: "Next"),
      primaryAction: UIAction { [weak self] _ in self?.turn(to: (self?.page ?? 0) + 1) })
    toolbarItems = [previousButton, .flexibleSpace(), nextButton]

    scroll.alwaysBounceVertical = true
    scroll.keyboardDismissMode = .interactive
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
      stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: Spacing.lg),
      stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -Spacing.lg),
    ])
    draw()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    navigationController?.setToolbarHidden(questions.count < 2, animated: false)
  }

  // MARK: State

  private func answered(_ question: TranscriptItem.Question) -> Bool {
    let words = (typed[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return !(picked[question.id] ?? []).isEmpty || !words.isEmpty || (question.freeText?.allowEmpty == true && typed[question.id] != nil)
  }

  private var complete: Bool { questions.allSatisfy { answered($0) || $0.skippable } }

  private func turn(to index: Int) {
    guard questions.indices.contains(index) else { return }
    view.endEditing(true)
    page = index
    UISelectionFeedbackGenerator().selectionChanged()
    draw()
  }

  private func toggle(_ option: TranscriptItem.PromptOption, in question: TranscriptItem.Question) {
    guard !submitting else { return }
    UISelectionFeedbackGenerator().selectionChanged()
    var ids = picked[question.id] ?? []
    if question.multiSelect {
      if let at = ids.firstIndex(of: option.id) { ids.remove(at: at) } else { ids.append(option.id) }
    } else {
      ids = [option.id]
    }
    picked[question.id] = ids
    // A choice replaces typed words, as typed words replace choices.
    typed[question.id] = nil
    draw()
    // A single choice on a page that isn't the last moves on.
    if !question.multiSelect, page < questions.count - 1 {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.turn(to: (self?.page ?? 0) + 1) }
    }
  }

  func textViewDidChange(_ textView: UITextView) {
    let question = questions[page]
    typed[question.id] = textView.text
    if !textView.text.isEmpty, !(picked[question.id] ?? []).isEmpty {
      picked[question.id] = []
      // Redraw the choices without taking the keyboard away.
      for case let button as UIButton in stack.arrangedSubviews {
        if let option = question.options.first(where: { $0.id == button.accessibilityIdentifier }) {
          button.configuration = Self.optionLook(option, selected: false, multi: question.multiSelect)
        }
      }
    }
    textView.viewWithTag(9)?.isHidden = !textView.text.isEmpty
    updateBars()
  }

  // MARK: Drawing

  private func draw() {
    stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    let question = questions[page]
    title =
      questions.count > 1
      ? "\(page + 1) / \(questions.count)"
      : isApproval
        ? String(localized: "orcaios.chat.approvalTitle", defaultValue: "Needs your approval")
        : String(localized: "orcaios.chat.questionTitle", defaultValue: "Question")
    if let header = question.header, !header.isEmpty {
      stack.addArrangedSubview(TextLabel(header.uppercased(), size: 12, weight: .semibold, color: Palette.textMuted))
    }
    stack.addArrangedSubview(TextLabel(question.text, size: 19, weight: .semibold, lines: 0))
    if !structured, let detail = prompt.detail, !detail.isEmpty {
      let body = TextLabel(size: 15, color: Palette.textSecondary, lines: 0)
      body.text = detail
      stack.addArrangedSubview(body)
    }
    if question.multiSelect {
      stack.addArrangedSubview(
        TextLabel(String(localized: "orcaios.chat.chooseAny", defaultValue: "Choose any that apply"), size: 13, color: Palette.textMuted))
    }
    stack.setCustomSpacing(Spacing.md, after: stack.arrangedSubviews.last!)
    let chosen = picked[question.id] ?? []
    for option in question.options {
      let button = UIButton(
        configuration: Self.optionLook(option, selected: chosen.contains(option.id), multi: question.multiSelect),
        primaryAction: UIAction { [weak self] _ in self?.toggle(option, in: question) })
      button.accessibilityIdentifier = option.id
      button.accessibilityTraits = chosen.contains(option.id) ? [.button, .selected] : .button
      button.contentHorizontalAlignment = .leading
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
      stack.addArrangedSubview(button)
    }
    if let freeText = question.freeText {
      let field = UITextView()
      field.font = .systemFont(ofSize: 16)
      field.backgroundColor = Palette.bgRaised.withAlphaComponent(0.6)
      field.layer.cornerRadius = Radius.control
      field.layer.cornerCurve = .continuous
      field.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
      field.isScrollEnabled = false
      field.text = typed[question.id]
      field.delegate = self
      field.heightAnchor.constraint(greaterThanOrEqualToConstant: freeText.multiline ? 88 : 46).isActive = true
      let placeholder = UILabel()
      placeholder.text = freeText.placeholder ?? String(localized: "chat.ask.answerPlaceholder", defaultValue: "Type your answer")
      placeholder.textColor = Palette.textMuted
      placeholder.font = field.font
      placeholder.tag = 9
      placeholder.isHidden = !(field.text ?? "").isEmpty
      placeholder.translatesAutoresizingMaskIntoConstraints = false
      field.addSubview(placeholder)
      NSLayoutConstraint.activate([
        placeholder.leadingAnchor.constraint(equalTo: field.leadingAnchor, constant: 15),
        placeholder.topAnchor.constraint(equalTo: field.topAnchor, constant: 12),
      ])
      stack.setCustomSpacing(Spacing.md, after: stack.arrangedSubviews.last!)
      stack.addArrangedSubview(field)
    }
    error.isHidden = true
    stack.addArrangedSubview(error)
    updateBars()
  }

  private func updateBars() {
    previousButton.isEnabled = page > 0 && !submitting
    nextButton.isEnabled = page < questions.count - 1 && !submitting
    navigationItem.rightBarButtonItem?.isEnabled = complete && !submitting
  }

  /// An answer as a glass button; the picked one is the tinted, prominent glass.
  private static func optionLook(_ option: TranscriptItem.PromptOption, selected: Bool, multi: Bool) -> UIButton.Configuration {
    var look = selected ? UIButton.Configuration.prominentGlass() : UIButton.Configuration.glass()
    look.title = option.label
    look.subtitle = option.description
    look.titleAlignment = .leading
    look.cornerStyle = .large
    look.baseForegroundColor = selected ? .white : Palette.textPrimary
    if selected { look.baseBackgroundColor = Palette.accentBlue }
    let mark = multi ? (selected ? "checkmark.square.fill" : "square") : (selected ? "checkmark.circle.fill" : "circle")
    look.image = UIImage(systemName: mark)
    look.imagePadding = 12
    look.contentInsets = .init(top: 12, leading: 14, bottom: 12, trailing: 14)
    return look
  }

  // MARK: Submit

  /// Stays open while the answer travels; a refusal keeps every answer for a retry.
  private func submit() {
    guard complete, !submitting else { return }
    view.endEditing(true)
    let response: Response
    if structured {
      response = .answers(
        questions.compactMap { question in
          let words = (typed[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
          let ids = picked[question.id] ?? []
          if ids.isEmpty && words.isEmpty && typed[question.id] == nil { return nil }
          return .init(questionId: question.id, optionIds: words.isEmpty ? ids : [], other: words.isEmpty ? nil : words)
        })
    } else {
      guard let id = picked[""]?.first else { return }
      response = .option(id)
    }
    submitting = true
    updateBars()
    Task {
      if let refusal = await onAnswer(response) {
        submitting = false
        updateBars()
        error.text = refusal
        error.isHidden = false
        UINotificationFeedbackGenerator().notificationOccurred(.error)
      } else {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        dismiss(animated: true)
      }
    }
  }
}
