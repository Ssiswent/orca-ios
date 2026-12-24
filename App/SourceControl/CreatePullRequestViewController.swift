import OrcaCore
import UIKit

/// Create a pull request for the branch (PrCreateSheet.tsx): the title and description seeded from the host's
/// prefill and the branch's commits, Write with AI, the base, and Create as draft. Create commits, publishes and
/// syncs the branch as it needs, naming each step; what was written is kept until the review is made.
final class CreatePullRequestViewController: UIViewController, UITextViewDelegate {
  private let session: HostSession
  private let worktreeId: String
  private let branch: String
  private let baseRef: String?
  private let eligibility: HostedReviewEligibility?
  /// The hub's commit box, for changes Create commits on the way.
  var commitMessage: () -> String = { "" }
  var didCommit: (String) -> Void = { _ in }
  var onFixCommit: (CommitFailure) -> Void = { _ in }
  var onCreated: (HostedReviewCreateIntent.Created) -> Void = { _ in }
  /// Closed after a try that ended without a review.
  var onClose: () -> Void = {}
  private let titleView = UITextView()
  private let titlePlaceholder = UILabel()
  private let bodyView = UITextView()
  private let bodyPlaceholder = UILabel()
  private let baseButton = UIButton(type: .system)
  private let draftSwitch = UISwitch()
  private let aiButton = UIButton(type: .system)
  private let progressRow = UIStackView()
  private let progressLabel = TextLabel(size: Typography.metaSize, color: Palette.textSecondary, lines: 0)
  private let errorLabel = TextLabel(size: Typography.metaSize, color: Palette.statusRed, lines: 0)
  private let commitFeedback = SourceControlFeedbackView()
  private let stack = UIStackView()
  private var base = "main"
  private var commitFailure: CommitFailure?
  private var showsCommitDetails = false
  private var creating = false
  private var tried = false
  private var generation: Task<Void, Never>?
  private var generating: Bool { generation != nil }

  init(session: HostSession, worktreeId: String, branch: String, baseRef: String?, eligibility: HostedReviewEligibility?) {
    self.session = session
    self.worktreeId = worktreeId
    self.branch = branch
    self.baseRef = baseRef
    self.eligibility = eligibility
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.sheetSurface
    title = String(format: String(localized: "pullRequest.createSheet.title", defaultValue: "Create %1$@"),
      HostedReviewText.review(eligibility?.provider))
    navigationItem.subtitle = branch
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      title: String(localized: "orcaios.sourceControl.create", defaultValue: "Create"), style: .prominent, target: self,
      action: #selector(create))

    let scroll = UIScrollView()
    scroll.alwaysBounceVertical = true
    scroll.keyboardDismissMode = .interactive
    view.addSubview(scroll)
    scroll.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: view.topAnchor),
      scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
    ])
    stack.axis = .vertical
    stack.spacing = Spacing.sm
    scroll.addSubview(stack)
    stack.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: Spacing.md),
      stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: Spacing.lg),
      stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -Spacing.lg),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -Spacing.xl),
    ])

    for text in [titleView, bodyView] {
      text.font = Typography.font(16)
      text.textColor = Palette.textPrimary
      text.backgroundColor = Palette.sheetGroup
      text.layer.cornerRadius = Radius.control
      text.textContainerInset = UIEdgeInsets(top: Spacing.md, left: Spacing.sm, bottom: Spacing.md, right: Spacing.sm)
      text.delegate = self
    }
    titleView.isScrollEnabled = false
    titleView.textContainer.maximumNumberOfLines = 3
    titleView.returnKeyType = .next
    titleView.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
    titlePlaceholder.text = String(localized: "pullRequest.createSheet.titleLabel", defaultValue: "Title")

    var baseRow = UIButton.Configuration.plain()
    baseRow.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: Spacing.md, bottom: 0, trailing: Spacing.md)
    baseRow.baseForegroundColor = Palette.textPrimary
    baseRow.background.backgroundColor = Palette.sheetGroup
    baseRow.background.cornerRadius = Radius.control
    baseRow.image = Lucide.chevronRight.image(size: 16)
    baseRow.imagePlacement = .trailing
    baseRow.imagePadding = Spacing.sm
    baseRow.titleLineBreakMode = .byTruncatingMiddle
    baseButton.configuration = baseRow
    baseButton.contentHorizontalAlignment = .fill
    baseButton.accessibilityHint = String(localized: "pullRequest.createSheet.searchBranches", defaultValue: "Search branches")
    baseButton.heightAnchor.constraint(equalToConstant: 48).isActive = true
    baseButton.addAction(UIAction { [weak self] _ in self?.pickBase() }, for: .touchUpInside)

    bodyView.heightAnchor.constraint(equalToConstant: 200).isActive = true
    bodyPlaceholder.text = String(localized: "pullRequest.createSheet.descriptionPlaceholder", defaultValue: "Optional")
    for (label, text) in [(titlePlaceholder, titleView), (bodyPlaceholder, bodyView)] {
      label.font = text.font
      label.textColor = Palette.textMuted
      label.isAccessibilityElement = false
      label.translatesAutoresizingMaskIntoConstraints = false
      text.addSubview(label)
      NSLayoutConstraint.activate([
        label.topAnchor.constraint(equalTo: text.topAnchor, constant: Spacing.md),
        label.leadingAnchor.constraint(equalTo: text.leadingAnchor, constant: Spacing.sm + 5),
      ])
    }
    titleView.accessibilityLabel = titlePlaceholder.text
    bodyView.accessibilityLabel = String(localized: "pullRequest.createSheet.descriptionLabel", defaultValue: "Description")

    var ai = UIButton.Configuration.plain()
    ai.contentInsets = .zero
    ai.image = Lucide.sparkles.image(size: 14, strokeWidth: 2.2)
    ai.imagePadding = Spacing.xs
    ai.baseForegroundColor = Palette.textPrimary
    ai.attributedTitle = AttributedString(
      String(localized: "pullRequest.createSheet.writeWithAi", defaultValue: "Write with AI"),
      attributes: AttributeContainer([.font: Typography.font(13, .semibold)]))
    aiButton.configuration = ai
    aiButton.addAction(UIAction { [weak self] _ in self?.writeWithAI() }, for: .touchUpInside)
    let descriptionLabel = TextLabel(
      String(localized: "pullRequest.createSheet.descriptionLabel", defaultValue: "Description"), size: 13, weight: .medium,
      color: Palette.textSecondary)
    let descriptionHeader = UIStackView(arrangedSubviews: [descriptionLabel, UIView(), aiButton])
    descriptionHeader.alignment = .center

    let draftRow = UIStackView(arrangedSubviews: [
      TextLabel(String(localized: "pullRequest.createSheet.draft", defaultValue: "Create as draft"), size: 15), UIView(), draftSwitch,
    ])
    draftRow.alignment = .center
    draftRow.isLayoutMarginsRelativeArrangement = true
    draftRow.directionalLayoutMargins = NSDirectionalEdgeInsets(top: Spacing.sm, leading: Spacing.lg, bottom: Spacing.sm, trailing: Spacing.lg)
    draftRow.backgroundColor = Palette.sheetGroup
    draftRow.layer.cornerRadius = Radius.control
    draftSwitch.accessibilityLabel = String(localized: "pullRequest.createSheet.draft", defaultValue: "Create as draft")

    func label(_ text: String) -> UIView {
      TextLabel(text, size: 13, weight: .medium, color: Palette.textSecondary)
    }
    stack.addArrangedSubview(label(String(localized: "pullRequest.createSheet.titleLabel", defaultValue: "Title")))
    stack.addArrangedSubview(titleView)
    stack.setCustomSpacing(Spacing.lg, after: titleView)
    stack.addArrangedSubview(descriptionHeader)
    stack.addArrangedSubview(bodyView)
    stack.setCustomSpacing(Spacing.lg, after: bodyView)
    stack.addArrangedSubview(label(String(localized: "pullRequest.createSheet.base", defaultValue: "Base")))
    stack.addArrangedSubview(baseButton)
    stack.setCustomSpacing(Spacing.lg, after: baseButton)
    stack.addArrangedSubview(draftRow)
    draftRow.isHidden = eligibility?.supportsDraft == false
    draftSwitch.addAction(UIAction { [weak self] _ in self?.keepDraft() }, for: .valueChanged)
    let spinner = UIActivityIndicatorView(style: .medium)
    spinner.startAnimating()
    spinner.setContentHuggingPriority(.required, for: .horizontal)
    progressRow.addArrangedSubview(spinner)
    progressRow.addArrangedSubview(progressLabel)
    progressRow.spacing = Spacing.sm
    progressRow.isHidden = true
    stack.addArrangedSubview(progressRow)
    stack.addArrangedSubview(errorLabel)
    errorLabel.isHidden = true
    stack.addArrangedSubview(commitFeedback)
    commitFeedback.backgroundColor = .clear
    commitFeedback.onFix = { [weak self] in
      guard let self, let failure = commitFailure else { return }
      dismiss(animated: true) { [onFixCommit] in onFixCommit(failure) }
    }
    commitFeedback.onToggleDetails = { [weak self] in
      guard let self else { return }
      showsCommitDetails.toggle()
      showCommitFailure()
    }
    seed()
    update()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    guard isBeingDismissed || navigationController?.isBeingDismissed == true else { return }
    // A late answer has nowhere to go once the sheet is gone.
    if generating { cancelGeneration() }
    if tried { onClose() }
  }

  /// The host's prefill, then GitHub's own default from the branch's commits (hosted-review-create-seed.ts).
  private func seed() {
    let api = session.api
    let worktreeId = worktreeId
    let branch = branch
    let repoId = session.worktree(id: worktreeId)?.repoId ?? ""
    if let kept = PullRequestDraftStore.create(host: session.host.id.uuidString, worktreeId: worktreeId, branch: branch) {
      base = kept.base
      titleView.text = kept.title
      bodyView.text = kept.body
      draftSwitch.isOn = kept.draft
      return
    }
    base = HostedReviewBase.branchName(eligibility?.defaultBaseRef ?? "main")
    titleView.text = eligibility?.title?.trimmingCharacters(in: .whitespaces).nilIfEmpty ?? Self.humanize(branch)
    bodyView.text = eligibility?.body ?? ""
    Task { [weak self] in
      guard let base = await api.branchSetup(worktreeId: worktreeId, repoId: repoId, review: nil).base.base else { return }
      let compare = try? await api.gitBranchCompare(worktreeId: worktreeId, baseRef: base)
      let page = try? await api.gitHistory(worktreeId: worktreeId, baseRef: nil)
      guard let self, let page, let count = compare?.commitsAhead, count > 0, page.items.count >= count else { return }
      let commits = Array(page.items.prefix(count))
      // A merge in range means the ahead count isn't the branch's own commits.
      guard !commits.contains(where: { $0.parentIds.count > 1 }) else { return }
      let subjects = commits.reversed().map { $0.subject.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
      guard !subjects.isEmpty, !edited, !generating, !creating else { return }
      let hostTitle = eligibility?.title?.trimmingCharacters(in: .whitespaces).nilIfEmpty
      let hostBody = eligibility?.body?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
      if subjects.count == 1 {
        if hostTitle == nil { titleView.text = subjects[0] }
        if hostBody == nil, bodyView.text.isEmpty { bodyView.text = commits[0].bodyAndCoAuthors.body }
      } else if hostBody == nil, bodyView.text.isEmpty {
        bodyView.text = subjects.map { "- \($0)" }.joined(separator: "\n")
      }
      update()
    }
  }

  /// `feature/fix-login_page` → "Fix login page".
  private static func humanize(_ branch: String) -> String {
    let leaf = branch.split(separator: "/").last.map(String.init) ?? branch
    let words = leaf.replacingOccurrences(of: "_", with: "-").split(separator: "-").joined(separator: " ")
    guard let first = words.first else { return branch }
    return first.uppercased() + words.dropFirst()
  }

  /// The form was changed by hand or by AI, so the seed leaves it alone and it outlives the sheet.
  private var edited = false

  private func keepDraft() {
    edited = true
    PullRequestDraftStore.saveCreate(
      PullRequestDraftStore.Create(title: titleView.text, body: bodyView.text, base: base, draft: draftSwitch.isOn),
      host: session.host.id.uuidString, worktreeId: worktreeId, branch: branch)
  }

  private func update() {
    titlePlaceholder.isHidden = !titleView.text.isEmpty
    bodyPlaceholder.isHidden = !bodyView.text.isEmpty
    let ready = !titleView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !base.isEmpty
    let locked = creating || generating
    navigationItem.rightBarButtonItem?.isEnabled = ready && !locked
    navigationItem.leftBarButtonItem?.isEnabled = !creating
    isModalInPresentation = creating
    aiButton.isEnabled = !creating
    aiButton.configuration?.showsActivityIndicator = generating
    titleView.isEditable = !locked
    bodyView.isEditable = !locked
    baseButton.isEnabled = !locked
    baseButton.configuration?.attributedTitle = AttributedString(
      base, attributes: AttributeContainer([.font: Typography.mono(15)]))
    draftSwitch.isEnabled = !creating
  }

  func textViewDidChange(_ textView: UITextView) {
    keepDraft()
    update()
  }

  func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
    guard textView === titleView, text.contains(where: \.isNewline) else { return true }
    if text == "\n" {
      bodyView.becomeFirstResponder()
    } else if let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
      let end = textView.position(from: start, offset: range.length), let range = textView.textRange(from: start, to: end)
    {
      textView.replace(range, withText: text.split(whereSeparator: \.isNewline).joined(separator: " "))
    }
    return false
  }

  private func pickBase() {
    view.endEditing(true)
    let picker = ReviewBasePickerViewController(
      api: session.api, repoId: session.worktree(id: worktreeId)?.repoId ?? "", current: base
    ) { [weak self] picked in
      guard let self else { return }
      base = picked
      keepDraft()
      update()
    }
    navigationController?.pushViewController(picker, animated: true)
  }

  private func cancelGeneration() {
    generation?.cancel()
    generation = nil
    let api = session.api
    let worktreeId = worktreeId
    Task { await api.cancelGeneratePullRequestFields(worktreeId: worktreeId) }
  }

  /// `git.generatePullRequestFields`; tapping again while it runs cancels.
  private func writeWithAI() {
    if generating {
      cancelGeneration()
      update()
      return
    }
    view.endEditing(true)
    errorLabel.isHidden = true
    let api = session.api
    let worktreeId = worktreeId
    let provider = eligibility?.provider ?? "github"
    let base = base
    let title = titleView.text ?? ""
    let body = bodyView.text ?? ""
    let draft = draftSwitch.isOn
    generation = Task { [weak self] in
      do {
        let fields = try await api.generatePullRequestFields(
          worktreeId: worktreeId, provider: provider, base: base, title: title, body: body, draft: draft)
        guard !Task.isCancelled, let self else { return }
        if !fields.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { titleView.text = fields.title }
        bodyView.text = fields.body
        keepDraft()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
      } catch {
        guard !Task.isCancelled else { return }
        self?.showError(PullRequestController.message(error))
      }
      self?.generation = nil
      self?.update()
    }
    update()
  }

  private func showError(_ message: String) {
    UINotificationFeedbackGenerator().notificationOccurred(.error)
    errorLabel.text = message
    errorLabel.isHidden = false
    UIAccessibility.post(notification: .announcement, argument: message)
  }

  private func showCommitFailure() {
    commitFeedback.show(
      reconnecting: false, failure: commitFailure, showsDetails: showsCommitDetails, fixing: false, error: nil)
  }

  @objc private func create() {
    guard !creating, !generating else { return }
    view.endEditing(true)
    creating = true
    tried = true
    commitFailure = nil
    showCommitFailure()
    errorLabel.isHidden = true
    let spinner = UIActivityIndicatorView(style: .medium)
    spinner.startAnimating()
    let createItem = navigationItem.rightBarButtonItem
    navigationItem.rightBarButtonItem = UIBarButtonItem(customView: spinner)
    update()
    let intent = HostedReviewCreateIntent(api: session.api, worktreeId: worktreeId, branch: branch, baseRef: baseRef)
    let fields = HostedReviewCreateIntent.Fields(
      title: titleView.text, body: bodyView.text, base: base, draft: draftSwitch.isOn)
    let provider = eligibility?.provider
    // Held for the run: the steps go on, and the hub's commit box is read, whatever happens to the sheet.
    Task {
      do {
        let created = try await intent.run(
          fields: fields, commitMessage: { await self.commitMessage() }, didCommit: { await self.didCommit($0) },
          progress: { await self.showProgress($0) })
        PullRequestDraftStore.saveCreate(nil, host: session.host.id.uuidString, worktreeId: worktreeId, branch: branch)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        tried = false
        dismiss(animated: true) { self.onCreated(created) }
      } catch {
        if case HostedReviewCreateFailure.commit(let failure) = error {
          UINotificationFeedbackGenerator().notificationOccurred(.error)
          commitFailure = failure
          showCommitFailure()
        } else {
          showError(HostedReviewText.failure(error, provider: provider))
        }
        creating = false
        progressRow.isHidden = true
        navigationItem.rightBarButtonItem = createItem
        update()
      }
    }
  }

  private func showProgress(_ step: HostedReviewCreateStep) {
    progressLabel.text = HostedReviewText.progress(step)
    progressRow.isHidden = false
  }
}

/// The base a review goes into (PrBasePicker.tsx): the project's branches by search, the current one checked.
final class ReviewBasePickerViewController: UITableViewController, UISearchResultsUpdating {
  private let api: HostAPI
  private let repoId: String
  private let current: String
  private let onPick: (String) -> Void
  private var branches: [String]?
  private var failed = false
  private var search: Task<Void, Never>?
  private var searched: String?

  init(api: HostAPI, repoId: String, current: String, onPick: @escaping (String) -> Void) {
    self.api = api
    self.repoId = repoId
    self.current = current
    self.onPick = onPick
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "pullRequest.createSheet.base", defaultValue: "Base")
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "branch")
    let field = UISearchController(searchResultsController: nil)
    field.searchResultsUpdater = self
    field.obscuresBackgroundDuringPresentation = false
    field.hidesNavigationBarDuringPresentation = false
    field.searchBar.placeholder = String(localized: "pullRequest.createSheet.searchBranches", defaultValue: "Search branches")
    field.searchBar.autocapitalizationType = .none
    navigationItem.searchController = field
    navigationItem.hidesSearchBarWhenScrolling = false
    load("")
  }

  func updateSearchResults(for searchController: UISearchController) {
    let query = searchController.searchBar.text?.trimmingCharacters(in: .whitespaces) ?? ""
    if query != searched { load(query) }
  }

  private func load(_ query: String) {
    let first = searched == nil
    searched = query
    failed = false
    search?.cancel()
    updateRows()
    search = Task { [weak self, api, repoId] in
      if !first { try? await Task.sleep(for: .milliseconds(200)) }
      guard !Task.isCancelled else { return }
      let found = try? await api.searchBranches(repoId: repoId, query: query)
      guard !Task.isCancelled, let self else { return }
      branches = found.map(HostedReviewBase.options) ?? []
      failed = found == nil
      updateRows()
    }
  }

  private func updateRows() {
    tableView.reloadData()
    guard let branches else {
      contentUnavailableConfiguration = UIContentUnavailableConfiguration.loading()
      return
    }
    guard branches.isEmpty else {
      contentUnavailableConfiguration = nil
      return
    }
    var empty = UIContentUnavailableConfiguration.empty()
    empty.text =
      failed
      ? String(localized: "pullRequest.createSheet.branchSearchFailed", defaultValue: "Branch search failed.")
      : String(localized: "pullRequest.createSheet.noBranches", defaultValue: "No matching branches")
    if failed {
      empty.button = .gray()
      empty.button.title = String(localized: "common.retry", defaultValue: "Retry")
      empty.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.load(self?.searched ?? "") }
    }
    contentUnavailableConfiguration = empty
  }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { branches?.count ?? 0 }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "branch", for: indexPath)
    let name = branches?[indexPath.row] ?? ""
    var content = cell.defaultContentConfiguration()
    content.text = name
    content.textProperties.numberOfLines = 2
    content.textProperties.lineBreakMode = .byTruncatingMiddle
    cell.contentConfiguration = content
    cell.accessoryType = name == current ? .checkmark : .none
    cell.tintColor = Palette.textPrimary
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    guard let name = branches?[indexPath.row] else { return }
    Haptics.select()
    onPick(name)
    navigationController?.popViewController(animated: true)
  }
}

private extension String {
  var nilIfEmpty: String? { isEmpty ? nil : self }
}
