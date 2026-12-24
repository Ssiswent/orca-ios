import OrcaCore
import UIKit

/// "Running now": what failed, the plan, what runs in the background and the chat's workers, each with its time.
/// Background work stops here; a worker opens.
final class ChatRunningSheet: UITableViewController {
  private enum Section: Equatable { case failed([DockWorker]), plan(ChatTasks), tasks([BackgroundTask]), workers([DockWorker]), stopAll }

  private let model: ChatSessionModel
  private let onTask: (BackgroundTask) -> Void
  private let onWorker: (DockWorker) -> Void
  private var sections: [Section] = []
  private var asks: [String: String] = [:]
  private var unlisted = false
  private var stopping: Set<String> = []
  private var isStoppingAll = false
  private var clock: Timer?

  init(model: ChatSessionModel, onTask: @escaping (BackgroundTask) -> Void, onWorker: @escaping (DockWorker) -> Void) {
    self.model = model
    self.onTask = onTask
    self.onWorker = onWorker
    super.init(style: .insetGrouped)
    title = String(localized: "chat.liveRail.title", defaultValue: "Running now")
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  static func sheet(
    model: ChatSessionModel, onTask: @escaping (BackgroundTask) -> Void, onWorker: @escaping (DockWorker) -> Void
  ) -> UIViewController {
    let navigation = UINavigationController(rootViewController: ChatRunningSheet(model: model, onTask: onTask, onWorker: onWorker))
    navigation.sheetPresentationController?.detents = [.medium(), .large()]
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    return navigation
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    clock?.invalidate()
    clock = nil
  }

  override func updateProperties() {
    super.updateProperties()
    let workers = model.dockWorkers
    let tasks = model.transcript.backgroundTasks
    let asks = Dictionary(
      model.workerApprovals.map { ($0.dispatchId, $0.tool ?? $0.title) }, uniquingKeysWith: { first, _ in first })
    var next: [Section] = []
    let failed = workers.filter(\.hasFailed)
    let live = workers.filter { !$0.hasFailed }
    if !failed.isEmpty { next.append(.failed(failed)) }
    if let plan = model.dockedTasks, !plan.entries.isEmpty { next.append(.plan(plan)) }
    let unlisted = model.transcript.hasUnlistedTasks
    if !tasks.isEmpty || unlisted { next.append(.tasks(tasks)) }
    if !live.isEmpty { next.append(.workers(live)) }
    if model.stopsBackgroundTasks, !tasks.isEmpty || unlisted { next.append(.stopAll) }
    if tasks.isEmpty, !unlisted { isStoppingAll = false }
    stopping.formIntersection(tasks.map(\.id))
    guard next != sections || asks != self.asks || unlisted != self.unlisted else { return }
    self.unlisted = unlisted
    self.asks = asks
    sections = next
    tableView.reloadData()
    // Nothing runs any more, so there is nothing to look at.
    if next.isEmpty, view.window != nil { dismiss(animated: true) }
  }

  /// Only the times change each second; the rows stay.
  private func tick() {
    for path in tableView.indexPathsForVisibleRows ?? [] {
      guard let label = tableView.cellForRow(at: path)?.accessoryView?.viewWithTag(1) as? TextLabel, let start = start(at: path) else { continue }
      label.text = ChatDockView.clock(since: start)
    }
  }

  private func start(at path: IndexPath) -> Date? {
    guard sections.indices.contains(path.section) else { return nil }
    switch sections[path.section] {
    case .tasks(let tasks) where tasks.indices.contains(path.row):
      return tasks[path.row].startedAt.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil }
    case .workers(let workers) where workers.indices.contains(path.row): return workers[path.row].startedAt
    default: return nil
    }
  }

  // MARK: Rows

  override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    switch sections[section] {
    case .failed(let workers), .workers(let workers): workers.count
    case .tasks(let tasks): tasks.count
    case .plan, .stopAll: 1
    }
  }

  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    switch sections[section] {
    case .failed: String(localized: "chat.liveRail.failedSection", defaultValue: "Failed")
    case .plan(let plan):
      String(localized: "chat.liveRail.planSection", defaultValue: "Plan") + " · "
        + String(
          format: String(localized: "chat.liveRail.planProgress", defaultValue: "%1$@ of %2$@ done"), "\(plan.completed)",
          "\(plan.entries.count)")
    case .tasks: String(localized: "chat.liveRail.tasksSection", defaultValue: "In the background")
    case .workers: String(localized: "chat.liveRail.workersSection", defaultValue: "Workers")
    case .stopAll: nil
    }
  }

  override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
    guard unlisted, case .tasks = sections[section] else { return nil }
    return String(localized: "session.backgroundTask.detailsUnavailable", defaultValue: "Task details are unavailable for this session.")
  }

  override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: path)
    cell.accessoryView = nil
    cell.contentView.subviews.filter { $0 is TaskListView }.forEach { $0.removeFromSuperview() }
    cell.selectionStyle = .default
    var content = UIListContentConfiguration.subtitleCell()
    content.textProperties.font = .systemFont(ofSize: 15)
    content.textProperties.color = Palette.textPrimary
    content.textProperties.numberOfLines = 2
    content.secondaryTextProperties.font = .systemFont(ofSize: 13)
    content.secondaryTextProperties.color = Palette.textMuted
    content.secondaryTextProperties.numberOfLines = 2
    content.imageProperties.tintColor = Palette.textMuted
    content.imageToTextPadding = Spacing.md
    switch sections[path.section] {
    case .failed(let workers), .workers(let workers):
      let worker = workers[path.row]
      content.image = AgentMark.menuImage(for: worker.agent ?? "", size: 18)
      content.text = worker.name
      content.secondaryText = detail(worker)
      if worker.hasFailed {
        content.secondaryTextProperties.color = Palette.statusRed
      } else if worker.needsYou || asks[worker.dispatchId] != nil {
        content.secondaryTextProperties.color = Palette.statusAmber
      }
      if !worker.hasFailed, let start = worker.startedAt { cell.accessoryView = accessory(start) }
    case .tasks(let tasks):
      let task = tasks[path.row]
      content.image = ChatDockView.icon(task).image(size: 18, strokeWidth: 2)
      content.text = ChatDockView.name(task)
      content.directionalLayoutMargins.leading += CGFloat(min(task.depth, 3)) * 24
      content.secondaryText = ChatDockView.doing(task)
      if content.secondaryText == nil, let tokens = task.totalTokens, tokens > 0 {
        content.secondaryText = String(
          format: String(localized: "chat.subagentGroup.tokens", defaultValue: "%@ tokens"), ChatDockView.compact(tokens))
      }
      cell.accessoryView = accessory(start(at: path), stops: task)
    case .plan(let plan):
      cell.contentConfiguration = nil
      cell.selectionStyle = .none
      let list = TaskListView(inset: Spacing.lg)
      list.show(plan, header: false)
      cell.contentView.addSubview(list)
      list.pin(to: cell.contentView, insets: .init(top: 4, left: 0, bottom: 4, right: 0))
      return cell
    case .stopAll:
      content.text = String(localized: "chat.liveRail.stopAll", defaultValue: "Stop all")
      content.textProperties.color = Palette.statusRed
      content.textProperties.alignment = .center
      if isStoppingAll {
        content.textProperties.color = Palette.textMuted
        cell.selectionStyle = .none
      }
    }
    cell.contentConfiguration = content
    return cell
  }

  /// What it asks, why it failed, its own note, or its state.
  private func detail(_ worker: DockWorker) -> String {
    if let ask = asks[worker.dispatchId] {
      return String(format: String(localized: "chat.liveRail.asks", defaultValue: "Needs you: %1$@"), ask)
    }
    if ["failed", "unexpected"].contains(worker.state), let reason = worker.reason?.trimmingCharacters(in: .whitespaces), !reason.isEmpty {
      return reason
    }
    if worker.state == "running", let note = worker.note?.trimmingCharacters(in: .whitespaces), !note.isEmpty { return note }
    return switch worker.state {
    case "waiting", "coordinator": String(localized: "components.native-chat.workerDock.coordinator", defaultValue: "Waiting on coordinator")
    case "starting": String(localized: "components.native-chat.workerDock.starting", defaultValue: "Starting")
    case "idle": String(localized: "components.native-chat.workerDock.idle", defaultValue: "Idle")
    case "saving": String(localized: "components.native-chat.workerDock.saving", defaultValue: "Saving result…")
    case "failed": String(localized: "components.native-chat.workerDock.failed", defaultValue: "Failed")
    case "unexpected": String(localized: "components.native-chat.workerDock.unexpected", defaultValue: "Stopped unexpectedly")
    case "stopping": String(localized: "components.native-chat.workerDock.stopping", defaultValue: "Stopping…")
    case "unavailable": String(localized: "components.native-chat.workerDock.unavailable", defaultValue: "Status unknown")
    case "needs-you": String(localized: "chat.liveRail.needsYou", defaultValue: "Needs you")
    default: String(localized: "chat.liveRail.working", defaultValue: "Working")
    }
  }

  private func accessory(_ start: Date?, stops task: BackgroundTask? = nil) -> UIView {
    let time = TextLabel(size: 13, color: Palette.textMuted, tabular: true)
    time.tag = 1
    time.text = start.map(ChatDockView.clock(since:))
    let row = UIStackView(arrangedSubviews: [time])
    row.spacing = Spacing.sm
    row.alignment = .center
    if let task, task.stoppable {
      let isStopping = isStoppingAll || stopping.contains(task.id)
      let stop = ChatTrayCard.iconButton(
        .circleX, label: String(localized: "session.backgroundTask.stop", defaultValue: "Stop"), color: Palette.statusRed
      ) { [weak self] in self?.stop(task) }
      stop.isEnabled = !isStopping
      stop.configuration?.showsActivityIndicator = isStopping
      row.addArrangedSubview(stop)
    }
    // Room for the longest time, so a new digit never clips.
    row.frame.size = CGSize(width: (task?.stoppable == true ? 44 : 0) + 56, height: 40)
    time.textAlignment = .right
    return row
  }

  private func stop(_ task: BackgroundTask?) {
    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    if let task { stopping.insert(task.id) } else { isStoppingAll = true }
    tableView.reloadData()
    Task {
      guard let refusal = await model.stopBackgroundTask(task?.id) else { return }
      if let task { stopping.remove(task.id) } else { isStoppingAll = false }
      tableView.reloadData()
      Toast.shared.show(ChatViewController.words(for: refusal, agent: model.agent), kind: .error)
    }
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
    tableView.deselectRow(at: path, animated: true)
    switch sections[path.section] {
    case .failed(let workers), .workers(let workers):
      let worker = workers[path.row]
      dismiss(animated: true) { [onWorker] in onWorker(worker) }
    case .tasks(let tasks):
      let task = tasks[path.row]
      dismiss(animated: true) { [onTask] in onTask(task) }
    case .stopAll:
      if !isStoppingAll { stop(nil) }
    case .plan: break
    }
  }
}

extension ChatViewController {
  func showRunning() {
    present(
      ChatRunningSheet.sheet(
        model: model, onTask: { [weak self] in self?.openBackgroundTask($0) },
        onWorker: { [weak self] in self?.openWorker($0.dispatchId, name: $0.name) }), animated: true)
  }
}
