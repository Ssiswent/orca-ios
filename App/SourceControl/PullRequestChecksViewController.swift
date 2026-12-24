import OrcaCore
import UIKit

/// The PR's checks (PrChecksScreen.tsx): a bar split by outcome and the counts in words, then Failing and
/// Cancelled with Fix and Rerun, Running, Passed folded to one row, and Neutral. It rereads while open.
final class PullRequestChecksViewController: UIViewController {
  private let controller: PullRequestController
  private let scroll = UIScrollView()
  private let stack = UIStackView()
  private var observation: PRObservation?
  private var pollTask: Task<Void, Never>?
  private var showPassed = false
  private var opened = Set<String>()
  private var logs = Set<String>()
  private var openedFirst = false

  init(controller: PullRequestController) {
    self.controller = controller
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit { pollTask?.cancel() }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
    title = String(localized: "pullRequest.checksSection.title", defaultValue: "Checks")
    navigationItem.largeTitleDisplayMode = .never
    scroll.alwaysBounceVertical = true
    stack.axis = .vertical
    stack.spacing = Spacing.md
    view.addSubview(scroll)
    scroll.pin(to: view)
    scroll.addSubview(stack)
    stack.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: Spacing.sm),
      stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: Spacing.lg),
      stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -Spacing.lg),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -Spacing.xl),
    ])
    let refresh = UIRefreshControl()
    refresh.addAction(UIAction { [weak self] _ in self?.controller.reread() }, for: .valueChanged)
    scroll.refreshControl = refresh
    observation = controller.observe { [weak self] in self?.rebuild() }
    controller.loadAgentLabel(.fixChecks)
    rebuild()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    // Live while open, as the official screen polls instead of offering a refresh button.
    pollTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(15))
        guard !Task.isCancelled else { return }
        self?.controller.reread()
      }
    }
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    pollTask?.cancel()
  }

  private func rebuild() {
    scroll.refreshControl?.endRefreshing()
    stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    guard let pr = controller.pr else {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      stack.addArrangedSubview(spinner)
      return
    }
    navigationItem.subtitle = pr.label
    let checks = PullRequestCheck.sortedBySeverity(controller.checks)
    let failing = checks.filter { $0.outcome == .failed && !$0.isCancelled }
    let cancelled = checks.filter { $0.outcome == .failed && $0.isCancelled }
    let running = checks.filter { $0.outcome == .pending }
    let passed = checks.filter { $0.outcome == .passed }
    let other = checks.filter { $0.outcome == .neutral }
    if !openedFirst, !failing.isEmpty || !cancelled.isEmpty {
      // The first few say what broke without a tap.
      openedFirst = true
      let first = (failing + cancelled).prefix(3)
      opened = Set(first.map(\.key))
      first.forEach(controller.loadCheckDetails)
      return rebuild()
    }
    updateRerun(checks)
    if let summary = summary(failing: failing.count, cancelled: cancelled.count, running: running.count, passed: passed.count) {
      stack.addArrangedSubview(summary)
    }
    if let error = controller.checksError {
      stack.addArrangedSubview(TextLabel(error, size: 13, color: Palette.statusRed, lines: 0))
    } else if checks.isEmpty {
      stack.addArrangedSubview(
        TextLabel(
          String(localized: "pullRequest.checksSection.noChecks", defaultValue: "No checks"), size: Typography.bodySize,
          color: Palette.textSecondary))
    }
    for (title, list) in [
      (String(localized: "pullRequest.screens.failing", defaultValue: "Failing"), failing),
      (String(localized: "pullRequest.checkStatus.cancelled", defaultValue: "Cancelled"), cancelled),
    ] where !list.isEmpty {
      section(title, rows: list.map { failureRow($0, pr: pr) })
    }
    if !failing.isEmpty || !cancelled.isEmpty {
      if !canLaunchAgent {
        stack.addArrangedSubview(
          TextLabel(
            String(
              localized: "session.prAiTriageLaunch.updateRequired",
              defaultValue: "Update Orca on this host to start an agent from your phone."),
            size: 13, color: Palette.textMuted, lines: 0))
      }
      if let notice = controller.agentNotice(.fixChecks) {
        stack.addArrangedSubview(
          TextLabel(notice.text, size: 13, color: notice.failed ? Palette.statusRed : Palette.textSecondary, lines: 0))
      }
      if let error = controller.error {
        stack.addArrangedSubview(TextLabel(error, size: 13, color: Palette.statusRed, lines: 0))
      }
    }
    if !running.isEmpty {
      section(
        String(localized: "pullRequest.screens.runningSection", defaultValue: "Running"),
        rows: running.map {
          row(
            $0, tone: .running,
            subtitle: $0.status == "queued"
              ? String(localized: "pullRequest.screens.queued", defaultValue: "Queued")
              : String(localized: "pullRequest.screens.inProgress", defaultValue: "In progress"))
        })
    }
    if !passed.isEmpty {
      let names = passed.prefix(3).map(\.name).joined(separator: ", ")
      let folded =
        passed.count > 3
        ? String.localizedStringWithFormat(
          String(localized: "pullRequest.screens.namesAndMore", defaultValue: "%1$@ and %2$lld more"), names, passed.count - 3)
        : names
      let chevron = LucideView(showPassed ? .chevronUp : .chevronDown, size: 16, strokeWidth: 2.2, color: Palette.textMuted)
      let header = ListRowView(
        title: String.localizedStringWithFormat(
          String(localized: "pullRequest.checksSection.passed", defaultValue: "%lld passed"), passed.count),
        subtitle: showPassed ? nil : folded, leading: LucideView(.circleCheck, size: 20, color: Palette.statusGreen),
        accessory: chevron
      ) { [weak self] in
        guard let self else { return }
        Haptics.select()
        showPassed.toggle()
        rebuild()
      }
      section(
        String(localized: "pullRequest.screens.passedSection", defaultValue: "Passed"),
        rows: [header] + (showPassed ? passed.map { row($0, tone: .passed) } : []))
    }
    if !other.isEmpty {
      section(
        String(localized: "pullRequest.screens.neutralSection", defaultValue: "Neutral"),
        rows: other.map { row($0, tone: .other) })
    }
  }

  private var canLaunchAgent: Bool { controller.session.status?.supports(HostCapability.agentLaunch) == true }

  /// One Rerun for the page, there only when something can be rerun.
  private func updateRerun(_ checks: [PullRequestCheck]) {
    guard checks.contains(where: \.isBroken), controller.pr?.isOpen == true else { return navigationItem.rightBarButtonItem = nil }
    if controller.isBusy(.rerun) {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      navigationItem.rightBarButtonItem = UIBarButtonItem(customView: spinner)
      return
    }
    let rerun = UIBarButtonItem(
      image: Lucide.rotateCw.image(size: 20),
      primaryAction: UIAction { [weak self] _ in
        Haptics.select()
        self?.controller.rerunFailedChecks()
      })
    rerun.accessibilityLabel = String(localized: "pullRequest.screens.rerunFailed", defaultValue: "Rerun failed checks")
    navigationItem.rightBarButtonItem = rerun
  }

  private func section(_ title: String, rows: [UIView]) {
    let label = SectionLabelView(title)
    stack.addArrangedSubview(label)
    stack.setCustomSpacing(Spacing.xs, after: label)
    stack.addArrangedSubview(ListGroupView(rows: rows, separatorInset: ListRowView.leadingInset))
  }

  private enum Tone { case running, passed, other }

  private func row(_ check: PullRequestCheck, tone: Tone, subtitle: String? = nil) -> UIView {
    let icon: LucideView =
      switch tone {
      case .running: LucideView(.loaderCircle, size: 20, color: Palette.statusAmber)
      case .passed: LucideView(.circleCheck, size: 20, color: Palette.statusGreen)
      case .other: LucideView(.circleMinus, size: 20, color: Palette.textMuted)
      }
    let url = check.url.flatMap(URL.init(string:))
    let row = ListRowView(
      title: check.name, subtitle: subtitle, leading: icon,
      accessory: url == nil ? nil : LucideView(.arrowUpRight, size: 16, strokeWidth: 2.2, color: Palette.textMuted),
      onPress: url.map { url in { UIApplication.shared.open(url) } })
    if url != nil {
      row.accessibilityHint = String(
        format: String(localized: "pullRequest.checksSection.openOnWeb", defaultValue: "Open %1$@ on the web"), check.name)
    }
    return row
  }

  private static func duration(_ seconds: Int) -> String {
    if seconds < 60 {
      return String(format: String(localized: "pullRequest.screens.durationSeconds", defaultValue: "%1$@s"), "\(seconds)")
    }
    if seconds < 3600 {
      return String(
        format: String(localized: "pullRequest.screens.durationMinutes", defaultValue: "%1$@m %2$@s"), "\(seconds / 60)",
        "\(seconds % 60)")
    }
    return String(
      format: String(localized: "pullRequest.screens.durationHours", defaultValue: "%1$@h %2$@m"), "\(seconds / 3600)",
      "\(seconds % 3600 / 60)")
  }

  /// A failing or cancelled check (PrCheckFailureRow.tsx): tapping opens its error and Fix; its log is in the menu.
  private func failureRow(_ check: PullRequestCheck, pr: PullRequestInfo) -> UIView {
    let key = check.key
    let isOpen = opened.contains(key)
    let subtitle =
      check.isCancelled
      ? String(localized: "pullRequest.checkStatus.cancelled", defaultValue: "Cancelled")
      : check.seconds.map {
        String(
          format: String(localized: "pullRequest.screens.failedAfter", defaultValue: "Failed after %1$@"), Self.duration($0))
      } ?? String(localized: "pullRequest.screens.failed", defaultValue: "Failed")
    let row = ListRowView(
      title: check.name, subtitle: subtitle,
      leading: LucideView(
        check.isCancelled ? .circleMinus : .circleX, size: 20, color: check.isCancelled ? Palette.textMuted : Palette.statusRed)
    ) { [weak self] in
      guard let self else { return }
      Haptics.select()
      toggle(check)
    }
    row.accessibilityTraits = .button
    row.accessibilityExpandedStatus = isOpen ? .expanded : .collapsed
    var configuration = UIButton.Configuration.plain()
    configuration.image = Lucide.ellipsis.image(size: 18)
    configuration.baseForegroundColor = Palette.textSecondary
    let more = UIButton(configuration: configuration)
    more.menu = UIMenu(children: menu(check, pr: pr))
    more.showsMenuAsPrimaryAction = true
    more.accessibilityLabel = String(
      format: String(localized: "pullRequest.screens.checkActions", defaultValue: "More for %1$@"), check.name)
    more.setContentCompressionResistancePriority(.required, for: .horizontal)
    more.setContentHuggingPriority(.required, for: .horizontal)
    let header = UIStackView(arrangedSubviews: [row, more])
    header.alignment = .center
    let column = UIStackView(arrangedSubviews: [header])
    column.axis = .vertical
    if isOpen { column.addArrangedSubview(failureBody(check)) }
    return column
  }

  private func toggle(_ check: PullRequestCheck) {
    if opened.remove(check.key) == nil {
      opened.insert(check.key)
      controller.loadCheckDetails(check)
    } else {
      logs.remove(check.key)
    }
    rebuild()
  }

  private func menu(_ check: PullRequestCheck, pr: PullRequestInfo) -> [UIMenuElement] {
    let showsLog = logs.contains(check.key)
    var items: [UIMenuElement] = [
      UIAction(
        title: showsLog
          ? String(localized: "pullRequest.screens.hideLog", defaultValue: "Hide log")
          : String(localized: "pullRequest.screens.viewLog", defaultValue: "View log"), image: Lucide.fileText.image(size: 18)
      ) { [weak self] _ in
        guard let self else { return }
        if logs.remove(check.key) == nil {
          logs.insert(check.key)
          opened.insert(check.key)
          controller.loadCheckDetails(check)
        }
        rebuild()
      }
    ]
    if case .loaded(let details?) = controller.checkDetails[check.key], let error = details.failure {
      items.append(
        UIAction(
          title: String(localized: "pullRequest.screens.copyError", defaultValue: "Copy error"), image: Lucide.copy.image(size: 18)
        ) { _ in
          UIPasteboard.general.string = [error.locator, error.title, error.message].compactMap { $0 }.filter { !$0.isEmpty }
            .joined(separator: "\n")
        })
    }
    if let url = check.url.flatMap(URL.init(string:)) {
      items.append(
        UIAction(
          title: pr.isGitLab
            ? String(localized: "pullRequest.menu.openOnGitLab", defaultValue: "Open on GitLab")
            : String(localized: "pullRequest.screens.openOnGitHub", defaultValue: "Open on GitHub"),
          image: Lucide.externalLink.image(size: 18)
        ) { _ in UIApplication.shared.open(url) })
    }
    return items
  }

  private func failureBody(_ check: PullRequestCheck) -> UIView {
    let column = UIStackView()
    column.axis = .vertical
    column.alignment = .leading
    column.spacing = Spacing.md
    column.isLayoutMarginsRelativeArrangement = true
    column.directionalLayoutMargins = NSDirectionalEdgeInsets(
      top: 0, leading: ListRowView.leadingInset, bottom: Spacing.lg, trailing: Spacing.lg)
    func add(_ text: String, color: UIColor = Palette.textSecondary, lines: Int = 0, mono: Bool = false) {
      let label = TextLabel(text, size: Typography.metaSize, color: color, lines: lines)
      if mono { label.font = Typography.mono(Typography.metaSize) }
      column.addArrangedSubview(label)
    }
    let showsLog = logs.contains(check.key)
    switch controller.checkDetails[check.key] {
    case nil, .loading:
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      column.addArrangedSubview(spinner)
    case .failed(let message):
      add(message, color: Palette.statusRed)
    case .loaded(let details):
      if let error = details?.failure {
        let texts: [(String?, UIColor, Int, Bool)] = [
          (error.locator, Palette.textMuted, 1, true), (error.title, Palette.textPrimary, 2, false),
          (error.message, Palette.statusRed, 6, true),
        ]
        let block = UIStackView(
          arrangedSubviews: texts.compactMap { text, color, lines, mono in
            guard let text, !text.isEmpty else { return nil }
            let label = TextLabel(text, size: Typography.metaSize, color: color, lines: lines)
            if mono { label.font = Typography.mono(Typography.metaSize) }
            return label
          })
        block.axis = .vertical
        block.spacing = Spacing.xs
        let edge = UIView()
        edge.backgroundColor = check.isCancelled ? Palette.textMuted : Palette.statusRed
        edge.widthAnchor.constraint(equalToConstant: 2).isActive = true
        let quoted = UIStackView(arrangedSubviews: [edge, block])
        quoted.spacing = Spacing.md
        column.addArrangedSubview(quoted)
      } else if let step = details?.failedStep {
        add(step, color: Palette.textPrimary, lines: 3)
      } else if !showsLog {
        add(String(localized: "pullRequest.prCheckDetail.noDetails", defaultValue: "No details available."))
      }
      if showsLog { addLog(details, to: column) }
    }
    if check.isBroken, canLaunchAgent {
      var configuration = UIButton.Configuration.gray()
      configuration.cornerStyle = .capsule
      configuration.image = Lucide.sparkles.image(size: 14, strokeWidth: 2.2)
      configuration.imagePadding = Spacing.xs
      configuration.baseForegroundColor = Palette.textPrimary
      configuration.showsActivityIndicator = controller.isBusy(.agent)
      configuration.attributedTitle = AttributedString(
        controller.agentLabel(.fixChecks).map {
          String(format: String(localized: "pullRequest.screens.fixWith", defaultValue: "Fix with %1$@"), $0)
        } ?? String(localized: "pullRequest.screens.fixWithAi", defaultValue: "Fix with AI"),
        attributes: AttributeContainer([.font: Typography.font(13, .semibold)]))
      let fix = UIButton(
        configuration: configuration,
        primaryAction: UIAction { [weak self] _ in
          guard let self else { return }
          controller.launchAgent(.fixChecks, prompt: controller.fixChecksPrompt([check]))
        })
      fix.isEnabled = !controller.isBusy(.agent)
      column.addArrangedSubview(fix)
    }
    return column
  }

  /// Everything the host sent on the run (PRCheckDetail.tsx): its summary, the annotations, and the jobs' log tails.
  private func addLog(_ details: PullRequestCheckRunDetails?, to column: UIStackView) {
    func heading(_ text: String) {
      column.addArrangedSubview(TextLabel(text, size: Typography.metaSize, weight: .semibold))
    }
    func line(_ text: String, color: UIColor = Palette.textSecondary) {
      column.addArrangedSubview(TextLabel(text, size: Typography.metaSize, color: color, lines: 0))
    }
    guard let details else {
      return line(String(localized: "pullRequest.checksSection.emptyJobLog", defaultValue: "No job log available yet."))
    }
    for text in [details.conclusion, details.title, details.summary].compactMap({ $0 }) { line(text) }
    if !details.annotations.isEmpty {
      heading(String(localized: "pullRequest.prCheckDetail.annotations", defaultValue: "Annotations"))
      for note in details.annotations.prefix(20) {
        line([note.locator, note.title, note.message].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n"))
      }
      if details.annotations.count > 20 {
        line(
          String(localized: "pullRequest.prCheckDetail.annotationsTruncated", defaultValue: "Showing first 20 annotations"),
          color: Palette.textMuted)
      }
    }
    if !details.jobs.isEmpty {
      heading(
        details.onlyFailedJobs
          ? String(localized: "pullRequest.prCheckDetailContent.failedJobs", defaultValue: "Failed jobs")
          : String(localized: "pullRequest.prCheckDetailContent.jobs", defaultValue: "Jobs"))
      for job in details.jobs.prefix(100) {
        line([job.name, job.state].filter { !$0.isEmpty }.joined(separator: " · "), color: Palette.textPrimary)
        for step in job.failedSteps { line(step, color: Palette.statusRed) }
        guard let log = job.logTail else {
          line(
            String(localized: "pullRequest.checksSection.emptyJobLog", defaultValue: "No job log available yet."),
            color: Palette.textMuted)
          continue
        }
        let text = UITextView()
        text.isEditable = false
        text.font = Typography.mono(11)
        text.textColor = Palette.textSecondary
        text.backgroundColor = Palette.bgBase
        text.layer.cornerRadius = Radius.control
        text.text = log
        text.heightAnchor.constraint(equalToConstant: 240).isActive = true
        column.addArrangedSubview(text)
        text.widthAnchor.constraint(equalTo: column.layoutMarginsGuide.widthAnchor).isActive = true
      }
      if details.jobs.count > 100 {
        line(String(localized: "pullRequest.prCheckDetail.jobsTruncated", defaultValue: "Showing first 100 jobs"), color: Palette.textMuted)
      }
    }
  }

  private func summary(failing: Int, cancelled: Int, running: Int, passed: Int) -> UIView? {
    guard failing + cancelled + running + passed > 0 else { return nil }
    let bar = UIStackView()
    bar.spacing = 3
    bar.distribution = .fill
    let parts: [(Int, UIColor)] = [
      (failing, Palette.statusRed), (cancelled, Palette.textMuted), (running, Palette.statusAmber), (passed, Palette.statusGreen),
    ]
    var first: UIView?
    var firstCount = 1
    for (count, color) in parts where count > 0 {
      let segment = UIView()
      segment.backgroundColor = color
      segment.layer.cornerRadius = 2
      bar.addArrangedSubview(segment)
      // Each segment's width follows its share, as flex weights do.
      if let first {
        segment.widthAnchor.constraint(equalTo: first.widthAnchor, multiplier: CGFloat(count) / CGFloat(firstCount)).isActive = true
      } else {
        first = segment
        firstCount = count
      }
    }
    bar.heightAnchor.constraint(equalToConstant: 4).isActive = true
    var rest: [String] = []
    if cancelled > 0 { rest.append("\(cancelled) \(String(localized: "pullRequest.checkStatus.cancelled", defaultValue: "Cancelled"))") }
    if running > 0 {
      rest.append(
        String.localizedStringWithFormat(String(localized: "pullRequest.screens.running", defaultValue: "%lld running"), running))
    }
    if passed > 0 {
      rest.append(
        String.localizedStringWithFormat(String(localized: "pullRequest.checksSection.passed", defaultValue: "%lld passed"), passed))
    }
    let counts = TextLabel(size: Typography.metaSize, color: Palette.textSecondary, lines: 0)
    var runs: [(String, UIColor)] = []
    if failing > 0 {
      runs.append(
        (
          String.localizedStringWithFormat(
            String(localized: "pullRequest.checksSection.failing", defaultValue: "%lld failing"), failing), Palette.statusRed
        ))
      if !rest.isEmpty { runs.append((" · ", Palette.textSecondary)) }
    }
    runs.append((rest.joined(separator: " · "), Palette.textSecondary))
    counts.runs = runs
    let dot = UIView()
    dot.backgroundColor = Palette.statusGreen
    dot.layer.cornerRadius = 3
    dot.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 6), dot.heightAnchor.constraint(equalToConstant: 6)])
    let live = UIStackView(arrangedSubviews: [
      dot, TextLabel(String(localized: "pullRequest.screens.live", defaultValue: "Live"), size: Typography.metaSize, color: Palette.textSecondary),
    ])
    live.spacing = Spacing.xs
    live.alignment = .center
    live.setContentHuggingPriority(.required, for: .horizontal)
    let row = UIStackView(arrangedSubviews: [counts, live])
    row.spacing = Spacing.sm
    row.alignment = .center
    let column = UIStackView(arrangedSubviews: [bar, row])
    column.axis = .vertical
    column.spacing = Spacing.sm
    return column
  }
}
