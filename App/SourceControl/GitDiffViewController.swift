import OrcaCore
import UIKit

/// One file to review and what it is compared with.
enum GitDiffItem: Hashable {
  /// A working-tree or staged change.
  case change(GitStatusEntry)
  /// Changed on this branch since it left its base.
  case branch(GitChangedFile)
  /// Changed by one commit.
  case commit(GitChangedFile)

  var path: String {
    switch self {
    case .change(let entry): entry.path
    case .branch(let file), .commit(let file): file.path
    }
  }

  var entry: GitStatusEntry? {
    if case .change(let entry) = self { return entry }
    return nil
  }

  var areaLabel: String {
    switch self {
    case .change(let entry):
      switch entry.area {
      case .staged: String(localized: "session.diffReviewScreenModel.staged", defaultValue: "Staged")
      case .unstaged: String(localized: "session.diffReviewScreenModel.unstaged", defaultValue: "Unstaged")
      case .untracked: String(localized: "components.diffReviewFileSummary.untracked", defaultValue: "Untracked")
      }
    case .branch: String(localized: "session.diffReviewScreenModel.branch", defaultValue: "Branch")
    case .commit: String(localized: "sourceControl.commitDetail.title", defaultValue: "Commit")
    }
  }

  /// Lock files, build output and generated code are read last (mobile-diff-review-queue.ts).
  private var isGenerated: Bool {
    let parts = path.split(separator: "/").map(String.init)
    let name = parts.last ?? path
    return ["package-lock.json", "pnpm-lock.yaml", "yarn.lock", "bun.lockb"].contains(name) || name.hasSuffix(".lock")
      || name.hasSuffix(".generated.ts") || name.hasSuffix(".generated.tsx") || parts.dropLast().contains("dist")
      || parts.dropLast().contains("coverage") || parts.dropFirst().dropLast().contains("build")
  }

  static func reviewOrder(_ items: [GitDiffItem]) -> [GitDiffItem] {
    items.filter { !$0.isGenerated } + items.filter(\.isGenerated)
  }
}

/// The files of one section, one diff at a time (source-control/review): lines with additions and removals
/// coloured, three lines of context around each change and the rest folded until tapped. The toolbar steps through
/// the files and stages, unstages or discards the one on show.
final class GitDiffViewController: UITableViewController {
  /// How a file that isn't a working-tree change is read.
  enum Comparison {
    case workingTree
    case branch(GitBranchCompareSummary)
    case commit(id: String, parentId: String?)
  }

  private let session: HostSession
  private let worktreeId: String
  private let comparison: Comparison
  private var items: [GitDiffItem]
  private var index: Int
  private var loadTask: Task<Void, Never>?
  private var item: GitDiffItem { items[index] }
  private var rows: [LineDiff.Row] = []
  private var numberWidth = 1
  private var busy = false

  init(session: HostSession, worktreeId: String, items: [GitDiffItem], open item: GitDiffItem, comparison: Comparison = .workingTree) {
    self.session = session
    self.worktreeId = worktreeId
    self.comparison = comparison
    let ordered = GitDiffItem.reviewOrder(items)
    self.items = ordered.contains(item) ? ordered : [item]
    index = self.items.firstIndex(of: item) ?? 0
    super.init(style: .plain)
  }

  deinit { loadTask?.cancel() }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.largeTitleDisplayMode = .never
    view.backgroundColor = Palette.editorSurface
    tableView.backgroundColor = Palette.editorSurface
    tableView.separatorStyle = .none
    tableView.register(DiffLineCell.self, forCellReuseIdentifier: DiffLineCell.reuseIdentifier)
    tableView.register(DiffFoldCell.self, forCellReuseIdentifier: DiffFoldCell.reuseIdentifier)
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      image: Lucide.copy.image(size: 18), style: .plain, target: nil, action: nil)
    navigationItem.rightBarButtonItem?.primaryAction = UIAction(
      title: String(localized: "session.sheets.copyPath", defaultValue: "Copy Path"), image: Lucide.copy.image(size: 18)
    ) { [weak self] _ in UIPasteboard.general.string = self?.item.path }
    showItem()
  }

  /// Puts the file at `index` on show.
  private func showItem() {
    let path = item.path as NSString
    title = path.lastPathComponent
    let folder = (path.deletingLastPathComponent as NSString).lastPathComponent
    let position = String(
      format: String(localized: "chat.ask.previewPosition", defaultValue: "%1$@ of %2$@"),
      "\(index + 1)", "\(items.count)")
    navigationItem.subtitle = [folder, item.areaLabel, items.count > 1 ? position : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    rows = []
    tableView.reloadData()
    updateToolbar()
    load()
  }

  /// Next and previous wrap around, as the official review does.
  private func step(_ offset: Int) {
    guard !busy, items.count > 1 else { return }
    Haptics.select()
    index = (index + offset + items.count) % items.count
    showItem()
    tableView.setContentOffset(CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: false)
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    navigationController?.setToolbarHidden(toolbarItems?.isEmpty ?? true, animated: animated)
  }

  private func load() {
    contentUnavailableConfiguration = UIContentUnavailableConfiguration.loading()
    let api = session.api
    let worktreeId = worktreeId
    let item = item
    let comparison = comparison
    loadTask?.cancel()
    loadTask = Task { [weak self] in
      do {
        let diff: GitFileDiff
        switch (item, comparison) {
        case (.change(let entry), _):
          diff = try await api.gitDiff(worktreeId: worktreeId, entry: entry)
        case (.branch(let file), .branch(let compare)):
          diff = try await api.gitBranchDiff(worktreeId: worktreeId, file: file, compare: compare)
        case (.commit(let file), .commit(let id, let parentId)):
          diff = try await api.gitCommitDiff(worktreeId: worktreeId, file: file, commitId: id, parentId: parentId)
        default:
          return
        }
        guard let self, !Task.isCancelled else { return }
        switch diff {
        case .text(let original, let modified):
          let rows = await Task.detached(priority: .userInitiated) {
            LineDiff.rows(LineDiff.diff(original: original, modified: modified))
          }.value
          guard !Task.isCancelled else { return }
          show(rows)
        case .binary:
          showNotice(
            String(localized: "components.diffReviewBody.binaryDiff", defaultValue: "Binary Diff"),
            String(
              localized: "components.diffReviewBody.binaryMessage",
              defaultValue: "This file cannot be rendered as text on mobile."))
        case .tooLarge:
          showNotice(
            String(localized: "components.diffReviewBody.diffTooLarge", defaultValue: "Diff Too Large"),
            String(
              localized: "components.diffReviewBody.tooLargeMessage",
              defaultValue: "This diff is too large for the mobile preview."))
        }
      } catch {
        guard !Task.isCancelled else { return }
        self?.showNotice(
          String(localized: "components.diffReviewBody.diffUnavailable", defaultValue: "Diff Unavailable"),
          (error as? RPCError)?.message ?? error.localizedDescription, retry: true)
      }
    }
  }

  private func show(_ rows: [LineDiff.Row]) {
    self.rows = rows
    let largest = rows.reduce(0) { result, row in
      guard case .line(let line) = row else { return result }
      return max(result, line.oldNumber ?? 0, line.newNumber ?? 0)
    }
    numberWidth = max(2, String(largest).count)
    contentUnavailableConfiguration = nil
    if rows.isEmpty {
      var config = UIContentUnavailableConfiguration.empty()
      config.text = String(localized: "sourceControl.content.emptyTitle", defaultValue: "No local changes")
      contentUnavailableConfiguration = config
    }
    tableView.reloadData()
  }

  private func showNotice(_ title: String, _ message: String?, retry: Bool = false) {
    var config = UIContentUnavailableConfiguration.empty()
    config.image = Lucide.fileText.image(size: 32)
    config.text = title
    config.secondaryText = message
    if retry {
      var button = UIButton.Configuration.gray()
      button.title = String(localized: "common.retry", defaultValue: "Retry")
      config.button = button
      config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.load() }
    }
    contentUnavailableConfiguration = config
  }

  // MARK: Actions

  private func updateToolbar() {
    var items: [UIBarButtonItem] = []
    let entry = item.entry
    let several = self.items.count > 1
    if several {
      let previous = UIBarButtonItem(
        image: Lucide.chevronLeft.image(size: 20), primaryAction: UIAction { [weak self] _ in self?.step(-1) })
      previous.accessibilityLabel = String(localized: "components.diffReviewFooter.previousFile", defaultValue: "Previous file")
      previous.isEnabled = !busy
      items += [previous, .fixedSpace(Spacing.sm)]
    }
    if entry?.canDiscard == true {
      let discard = UIBarButtonItem(
        title: String(localized: "sourceControl.fileRows.discard", defaultValue: "Discard"), style: .plain, target: nil,
        action: nil)
      discard.primaryAction = UIAction(
        title: String(localized: "sourceControl.fileRows.discard", defaultValue: "Discard"), attributes: .destructive
      ) { [weak self] _ in self?.confirmDiscard() }
      discard.tintColor = Palette.statusRed
      items.append(discard)
    }
    items.append(.flexibleSpace())
    if busy {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      items.append(UIBarButtonItem(customView: spinner))
    } else if entry?.canStage == true {
      let title =
        several
        ? String(localized: "components.diffReviewFooter.stageNext", defaultValue: "Stage · next file")
        : String(localized: "orcaios.sourceControl.stage", defaultValue: "Stage")
      let stage = UIBarButtonItem(title: title, style: .prominent, target: nil, action: nil)
      stage.primaryAction = UIAction(title: title) { [weak self] _ in
        self?.run { try await $0.gitStage(worktreeId: $1, path: $2.path) }
      }
      items.append(stage)
    } else if entry?.canUnstage == true {
      let title = String(localized: "components.diffReviewDrawers.unstageFile", defaultValue: "Unstage")
      let unstage = UIBarButtonItem(title: title, style: .prominent, target: nil, action: nil)
      unstage.primaryAction = UIAction(title: title) { [weak self] _ in
        self?.run { try await $0.gitUnstage(worktreeId: $1, paths: $2.unstagePaths) }
      }
      items.append(unstage)
    }
    if several {
      let next = UIBarButtonItem(
        image: Lucide.chevronRight.image(size: 20), primaryAction: UIAction { [weak self] _ in self?.step(1) })
      next.accessibilityLabel = String(localized: "components.diffReviewFooter.nextFile", defaultValue: "Next file")
      next.isEnabled = !busy
      items += [entry == nil ? .flexibleSpace() : .fixedSpace(Spacing.sm), next]
    }
    // The flexible space alone means this file has nothing to act on.
    toolbarItems = items.count > 1 ? items : []
  }

  /// Runs the change and opens the file after it; the last one goes back to the list, which reads status again.
  private func run(_ body: @escaping (HostAPI, String, GitStatusEntry) async throws -> Void) {
    guard !busy, let entry = item.entry else { return }
    busy = true
    updateToolbar()
    let api = session.api
    let worktreeId = worktreeId
    Task { [weak self] in
      do {
        try await body(api, worktreeId, entry)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        guard let self else { return }
        busy = false
        items.remove(at: index)
        if items.isEmpty {
          navigationController?.popViewController(animated: true)
        } else {
          index %= items.count
          showItem()
        }
      } catch {
        guard let self else { return }
        busy = false
        updateToolbar()
        let alert = UIAlertController(
          title: String(localized: "sourceControl.commitRunners.actionFailed", defaultValue: "Source control action failed"),
          message: (error as? RPCError)?.message ?? error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "common.ok", defaultValue: "OK"), style: .default))
        present(alert, animated: true)
      }
    }
  }

  private func confirmDiscard() {
    let alert = UIAlertController(
      title: String(localized: "sourceControl.modals.discardTitle", defaultValue: "Discard Change"),
      message: String(
        format: String(
          localized: "sourceControl.modals.discardConfirmMessage",
          defaultValue: "Discard changes to \"%1$@\"? This cannot be undone."), item.path),
      preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    alert.addAction(
      UIAlertAction(
        title: String(localized: "sourceControl.modals.discardButton", defaultValue: "Discard"), style: .destructive
      ) { [weak self] _ in self?.run { try await $0.gitDiscard(worktreeId: $1, path: $2.path) } })
    present(alert, animated: true)
  }

  // MARK: Table

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    switch rows[indexPath.row] {
    case .line(let line):
      let cell =
        tableView.dequeueReusableCell(withIdentifier: DiffLineCell.reuseIdentifier, for: indexPath) as! DiffLineCell
      cell.configure(line, numberWidth: numberWidth)
      return cell
    case .fold(let lines):
      let cell =
        tableView.dequeueReusableCell(withIdentifier: DiffFoldCell.reuseIdentifier, for: indexPath) as! DiffFoldCell
      cell.configure(count: lines.count)
      return cell
    }
  }

  override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
    if case .fold = rows[indexPath.row] { return true }
    return false
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    Haptics.select()
    guard case .fold(let lines) = rows[indexPath.row] else { return }
    rows.replaceSubrange(indexPath.row...indexPath.row, with: lines.map(LineDiff.Row.line))
    let inserted = (indexPath.row..<(indexPath.row + lines.count)).map { IndexPath(row: $0, section: 0) }
    tableView.performBatchUpdates {
      tableView.deleteRows(at: [indexPath], with: .fade)
      tableView.insertRows(at: inserted, with: .fade)
    }
  }
}

/// One diff line: its line number, a +/- sign and the text, wrapped, on the added/removed tint.
final class DiffLineCell: UITableViewCell {
  static let reuseIdentifier = "diffLine"

  private let numberLabel = UILabel()
  private let signLabel = UILabel()
  private let textLine = UILabel()
  private let gutter = UIView()
  private var numberWidthConstraint: NSLayoutConstraint!

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    let font = Typography.mono(12)
    numberLabel.font = font
    numberLabel.textColor = Palette.diffLineNumber
    numberLabel.textAlignment = .right
    signLabel.font = font
    signLabel.textAlignment = .center
    textLine.font = font
    textLine.numberOfLines = 0
    textLine.lineBreakMode = .byCharWrapping
    for view in [gutter, numberLabel, signLabel, textLine] {
      view.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(view)
    }
    let digit = ("0" as NSString).size(withAttributes: [.font: font]).width
    numberWidthConstraint = numberLabel.widthAnchor.constraint(equalToConstant: digit * 3)
    NSLayoutConstraint.activate([
      gutter.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      gutter.topAnchor.constraint(equalTo: contentView.topAnchor),
      gutter.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      gutter.trailingAnchor.constraint(equalTo: numberLabel.trailingAnchor, constant: Spacing.xs),
      numberLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Spacing.sm),
      numberLabel.firstBaselineAnchor.constraint(equalTo: textLine.firstBaselineAnchor),
      numberWidthConstraint,
      signLabel.leadingAnchor.constraint(equalTo: gutter.trailingAnchor),
      signLabel.widthAnchor.constraint(equalToConstant: digit * 2),
      signLabel.firstBaselineAnchor.constraint(equalTo: textLine.firstBaselineAnchor),
      textLine.leadingAnchor.constraint(equalTo: signLabel.trailingAnchor),
      textLine.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -Spacing.sm),
      textLine.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 1),
      textLine.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -1),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// A line of a diff in the chat. Without known numbers the gutter closes.
  func configure(_ kind: ChatEdit.Line.Kind, number: Int?, text: NSAttributedString, numberWidth: Int) {
    let line = LineDiff.Line(
      kind: kind == .added ? .added : kind == .removed ? .removed : .context, oldNumber: number, newNumber: number, text: " ")
    configure(line, numberWidth: numberWidth)
    if kind == .gap {
      textLine.text = "⋯"
      textLine.textColor = Palette.textMuted
      accessibilityLabel = String(localized: "chat.diffCard.diffGap", defaultValue: "Lines not shown")
    } else {
      accessibilityLabel = nil
      if text.length > 0 { textLine.attributedText = text }
    }
  }

  func configure(_ line: LineDiff.Line, numberWidth: Int) {
    let digit = ("0" as NSString).size(withAttributes: [.font: Typography.mono(12)]).width
    numberWidthConstraint.constant = ceil(digit * CGFloat(numberWidth))
    numberLabel.text = (line.kind == .removed ? line.oldNumber : line.newNumber).map(String.init)
    textLine.text = line.text.isEmpty ? " " : line.text.replacingOccurrences(of: "\t", with: "    ")
    switch line.kind {
    case .added:
      signLabel.text = "+"
      signLabel.textColor = Palette.diffAddedSign
      textLine.textColor = Palette.textPrimary
      contentView.backgroundColor = Palette.diffAddedBg
      gutter.backgroundColor = Palette.diffAddedGutter
    case .removed:
      signLabel.text = "−"
      signLabel.textColor = Palette.diffDeletedSign
      textLine.textColor = Palette.textPrimary
      contentView.backgroundColor = Palette.diffDeletedBg
      gutter.backgroundColor = Palette.diffDeletedGutter
    case .context:
      signLabel.text = " "
      textLine.textColor = Palette.textSecondary
      contentView.backgroundColor = Palette.editorSurface
      gutter.backgroundColor = .clear
    }
  }
}

/// Folded unchanged lines; tapping shows them.
private final class DiffFoldCell: UITableViewCell {
  static let reuseIdentifier = "diffFold"

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    backgroundColor = Palette.diffFoldBg
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(count: Int) {
    var content = UIListContentConfiguration.cell()
    content.text = String.localizedStringWithFormat(
      String(localized: "components.diffReviewBody.unchangedLines", defaultValue: "%lld unchanged lines"), count)
    content.textProperties.font = Typography.mono(12)
    content.textProperties.color = Palette.diffFoldText
    content.textProperties.alignment = .center
    content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0)
    contentConfiguration = content
    accessibilityLabel = String.localizedStringWithFormat(
      String(localized: "components.diffReviewBody.showUnchangedLines", defaultValue: "Show %lld unchanged lines"), count)
  }
}
