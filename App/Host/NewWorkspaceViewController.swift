import OrcaCore
import UIKit

/// Create worktree (new-workspace/creation/forms/NewWorktreeFormSheet.tsx): where it goes (project and the host it
/// runs on, connecting an SSH one first), what it starts from (a name, or an issue, pull or merge request, Linear or
/// Jira issue, or branch), the agent that starts in it, and folded options with the setup script. The button at the
/// bottom makes it on this desktop, asking first before running a setup script it hasn't trusted, and opens it.
final class NewWorkspaceViewController: UITableViewController {
  /// An agent choice; a nil id is a blank terminal.
  struct Agent: Equatable {
    let id: String?
    let title: String

    static let blank = Agent(
      id: nil,
      title: String(localized: "components.newWorktreeAgentSelection.blankTerminal", defaultValue: "Blank Terminal"))

    var image: UIImage {
      AgentMark.icon(for: id)?.image(size: 20)
        ?? Lucide.terminal.image(size: 20).withTintColor(Palette.textMuted, renderingMode: .alwaysOriginal)
    }
  }

  /// The official picker's order (TUI_AGENT_AUTO_PICK_ORDER) and names (TUI_AGENT_DISPLAY_NAMES).
  static let agentOrder = [
    "claude", "claude-agent-teams", "openclaude", "codex", "grok", "copilot", "opencode2", "opencode", "mimo-code", "ante",
    "trae", "muse", "dsh", "qoder", "qoder-cn", "zcode", "pi", "omp", "prime-agent", "gemini", "antigravity", "aider",
    "goose", "amp", "kilo", "kiro", "crush", "aug", "autohand", "cline", "codebuff", "freebuff", "command-code",
    "continue", "cursor", "droid", "kimi", "mistral-vibe", "qwen-code", "rovo", "hermes", "devin", "openclaw",
    "codebuddy", "jcode",
  ]
  static let agentNames: [String: String] = [
    "claude": "Claude", "claude-agent-teams": "Claude Agent Teams", "codebuddy": "CodeBuddy", "openclaude": "OpenClaude",
    "codex": "Codex", "devin": "Devin", "ante": "Ante", "trae": "Trae", "muse": "Muse", "dsh": "DeepSeek Harness",
    "zcode": "ZCode", "autohand": "Autohand Code", "opencode": "OpenCode", "opencode2": "OpenCode 2",
    "mimo-code": "MiMo Code", "pi": "Pi", "omp": "OMP", "prime-agent": "Prime Agent", "qoder": "Qoder CLI",
    "qoder-cn": "Qoder CLI China", "gemini": "Gemini", "antigravity": "Antigravity", "aider": "Aider", "goose": "Goose",
    "amp": "Amp", "kilo": "Kilocode", "kiro": "Kiro", "crush": "Charm", "aug": "Auggie", "cline": "Cline",
    "codebuff": "Codebuff", "freebuff": "Freebuff", "command-code": "Command Code", "continue": "Continue",
    "cursor": "Cursor", "droid": "Droid", "kimi": "Kimi", "mistral-vibe": "Mistral Vibe", "qwen-code": "Qwen Code",
    "rovo": "Rovo Dev", "hermes": "Hermes", "openclaw": "OpenClaw", "copilot": "GitHub Copilot", "grok": "Grok",
    "jcode": "Jcode",
  ]

  private static func agentChoice(_ id: String) -> Agent { Agent(id: id, title: agentNames[id] ?? id) }

  private enum Section { case addProject, location, ssh, start, agent, options, branch, setup }
  private enum Row: Equatable {
    case addProject(AddProjectViewController.Choice)
    case project, runOn, repos, ssh, start, agent, name, branchName, note, reuseBranch, newBranchName, setupRun, setupSkip
    case setupToggle, setupWait
  }
  private enum AgentCheck { case pending, failed, done }

  /// How a create's setup was settled: a forced choice from the trust prompt, and the approval it carries.
  private struct SetupApproval {
    var decision: String
    /// nil: repo-wide trust, nothing pinned.
    var hash: String?
  }

  private let session: HostSession
  private let onCreated: (String) -> Void
  /// Set where the new workspace may be on a server behind the desktop, whose projects are then offered too.
  private let onCreatedAnywhere: ((HostSession, String) -> Void)?
  private var repo: Repo?
  /// A project group with a folder, picked in place of a project: the workspace opens that folder.
  private var group: ProjectGroup?
  /// What was picked among each multi-repo project's repositories, kept while other projects are tried.
  private var memberChoices: [String: ProjectMemberChoices] = [:]
  private var sshLabels: [String: String] = [:]
  /// Until the host says which agents it has, the form offers the first one, as the official form does.
  private var agent = NewWorkspaceViewController.agentChoice("claude")
  private var agentChoices: [Agent] = [NewWorkspaceViewController.agentChoice("claude"), .blank]
  private var agentOverridden = false
  private var agentsFor: String?
  private var agentCheck = AgentCheck.pending

  private var availability = WorkspaceSourceAvailability()
  private var trust = OrcaHookTrust(nil)

  private var start: WorkspaceStart = .name
  /// The workspace name: typed, or seeded by the source picked.
  private var name = ""
  /// The name the picked source gave, which changes with it until the user types another.
  private var autoName: String?
  private var nameAutoManaged: Bool { !name.isEmpty && name == autoName }
  private var branchName = ""
  /// A picked branch is opened itself rather than branched off.
  private var reuseBranch = true
  /// Kept on the phone per desktop until a create succeeds (drafts/durable-draft-fields.ts).
  private var note = "" {
    didSet { UserDefaults.standard.set(note.isEmpty ? nil : note, forKey: noteKey) }
  }
  private var optionsOpen = false
  private var creating = false
  private var errorText: String?

  /// A pull or merge request's start point, read when it is picked.
  private var base: WorkspaceCreateRequest.HostedBase?
  private var baseTask: Task<Void, Never>?

  /// The picked project's setup script (`repo.hooks`) and what the user chose for it.
  private var setup: RepoSetupHooks?
  private var setupFor: String?
  private var setupChoice: String?
  private var runSetup = true
  /// Start the agent only after setup; nil until the user changes the project's own choice.
  private var agentWaits: Bool?
  private var retiredNames: [String] = []

  /// The picked SSH project's connection.
  private var ssh: SSHConnectionState?
  private var sshFor: String?
  /// Targets being connected, so leaving a project and coming back still shows it.
  private var connectingTargets = Set<String>()
  private var connecting: Bool { repo?.connectionId.map(connectingTargets.contains) ?? false }
  /// Once a page has been opened from here, the project is the user's choice.
  private var touched = false

  private let createButton = UIButton(configuration: .prominentGlass())
  private let errorLabel = UILabel()
  private lazy var creationFooter = makeFooter()

  /// A task the form was opened for.
  private let initialStart: WorkspaceStart?
  /// The form picked the project itself, so the desktop's default computer may move it.
  private let choosesProject: Bool

  /// The folder workspace the new one is attached to, whose name it takes.
  struct Parent {
    var workspaceId: String
    var name: String
  }
  private let parentWorkspace: Parent?

  init(
    session: HostSession, projects: [Repo], start: WorkspaceStart? = nil, parent: Parent? = nil, onCreated: @escaping (String) -> Void,
    onCreatedAnywhere: ((HostSession, String) -> Void)? = nil
  ) {
    self.onCreatedAnywhere = onCreatedAnywhere
    initialStart = start
    parentWorkspace = parent
    name = parent?.name ?? ""
    self.session = session
    self.onCreated = onCreated
    // The caller's pick of projects only chooses where the form opens; the picker lists every project.
    let visible = session.repos.filter { !$0.isHidden }
    let taskRepo: String? =
      switch start {
      case .workItem(let item), .gitlab(let item): item.repoId
      default: nil
      }
    let lastVisited = LastVisitedWorkspace.id(on: session).flatMap(session.worktree(id:))?.repoId
    repo =
      session.repos.first { $0.id == taskRepo }
      ?? (projects.isEmpty ? visible : projects).first { $0.id == lastVisited && !$0.isHidden }
      ?? projects.first ?? visible.first ?? session.repos.first
    choosesProject = start == nil && parent == nil && projects.count != 1
    super.init(style: .insetGrouped)
    note = UserDefaults.standard.string(forKey: noteKey) ?? ""
    // A kept note opens Options, so it isn't sent unseen.
    optionsOpen = !note.isEmpty
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var noteKey: String { "orca.newWorkspace.note.\(session.host.id.uuidString)" }

  static func sheet(
    session: HostSession, projects: [Repo], start: WorkspaceStart? = nil, parent: Parent? = nil,
    onCreated: @escaping (String) -> Void
  ) -> UIViewController {
    sheet(NewWorkspaceViewController(session: session, projects: projects, start: start, parent: parent, onCreated: onCreated))
  }

  /// For a workspace on the desktop or on any server behind it; `onCreated` is told which.
  static func sheet(session: HostSession, projects: [Repo], onCreatedAnywhere: @escaping (HostSession, String) -> Void) -> UIViewController {
    sheet(NewWorkspaceViewController(session: session, projects: projects, onCreated: { _ in }, onCreatedAnywhere: onCreatedAnywhere))
  }

  private static func sheet(_ form: NewWorkspaceViewController) -> UIViewController {
    let navigation = UINavigationController(rootViewController: form)
    if let sheet = navigation.sheetPresentationController {
      // About the form's own height, as the official drawer opens; the source picker grows it.
      sheet.detents = [.custom(identifier: .form) { min($0.maximumDetentValue, 560) }, .large()]
      sheet.prefersGrabberVisible = true
    }
    return navigation
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      title: String(localized: "common.cancel", defaultValue: "Cancel"),
      primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
    tableView.register(StartFieldCell.self, forCellReuseIdentifier: "start")
    tableView.register(LabeledFieldCell.self, forCellReuseIdentifier: "field")
    tableView.register(FormSectionHeader.self, forHeaderFooterViewReuseIdentifier: "header")
    tableView.keyboardDismissMode = .interactive
    tableView.sectionHeaderTopPadding = 0
    // The create button stays on the sheet's floor, as the official's does, above the home indicator.
    let footer = creationFooter
    if let host = navigationController?.view {
      footer.translatesAutoresizingMaskIntoConstraints = false
      host.addSubview(footer)
      let edge = UIScrollEdgeElementContainerInteraction()
      edge.scrollView = tableView
      edge.edge = .bottom
      footer.addInteraction(edge)
      NSLayoutConstraint.activate([
        footer.leadingAnchor.constraint(equalTo: host.leadingAnchor),
        footer.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        footer.bottomAnchor.constraint(equalTo: host.keyboardLayoutGuide.topAnchor),
      ])
    } else {
      tableView.tableFooterView = footer
    }
    if let initialStart { pick(initialStart, seededName: initialStart.seededName) }
    refresh()
    loadTargets()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    creationFooter.isHidden = false
    // Back from a picker: what it chose is drawn here.
    refresh()
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    // The keyboard-pinned footer is a sibling of the navigation stack, so pickers don't hide it for us.
    if isMovingFromParent || navigationController?.topViewController !== self {
      creationFooter.isHidden = true
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    // An error may wrap differently after an edit or rotation. Leave room to scroll the last field above it.
    let width = tableView.bounds.width
    guard width > 0 else { return }
    let height = creationFooter.systemLayoutSizeFitting(
      CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    ).height
    if tableView.tableFooterView === creationFooter {
      if abs(creationFooter.frame.height - height) > 0.5 {
        creationFooter.frame.size.height = height
        tableView.tableFooterView = creationFooter
      }
    } else if abs(tableView.contentInset.bottom - height) > 0.5 {
      tableView.contentInset.bottom = height
      tableView.verticalScrollIndicatorInsets.bottom = height
    }
  }

  // MARK: State

  private var isGit: Bool { repo.map { !$0.isFolder } ?? true }

  /// An SSH project that isn't connected can't make a workspace or search its sources yet.
  private var sshGated: Bool { group == nil && repo?.connectionId != nil && ssh?.isConnected != true }

  /// The picked branch, when a workspace can open it itself.
  private var reusableBranch: BranchRef? {
    if isGit, case .branch(let ref) = start, ref.canReuse { ref } else { nil }
  }

  private var groupTakesAgent: Bool { session.status?.supports("agent.launch.create-folder-workspace.v1") == true }

  private var createSupport: WorkspaceCreateSupport { WorkspaceCreateSupport(session.status) }

  /// The setup script will run and does more than open tabs, so an agent can wait for it.
  private var agentCanWait: Bool {
    guard let setup, setup.command != nil, setup.readsSetupConfig, !setup.opensTabsOnly, agent.id != nil else { return false }
    return setup.runPolicy == "ask" ? setupChoice == "run" : runSetup
  }

  private var sections: [(section: Section, rows: [Row])] {
    // Nothing to make a workspace in yet: the form is the ways to add a project, where the host takes one.
    if repo == nil {
      return AddProjectViewController.isOffered(by: session) && session.hasLiveWorktrees
        ? [(.addProject, AddProjectViewController.Choice.allCases.map(Row.addProject))] : []
    }
    if group != nil {
      return [(.location, [.project, .runOn]), (.start, [.name])] + (groupTakesAgent ? [(.agent, [.agent])] : [])
    }
    var options: [Row] = []
    var setupRows: [Row] = []
    if optionsOpen {
      if start != .name { options.append(.name) }
      if isGit {
        switch start {
        case .branch where reusableBranch != nil: break
        case .name, .branch, .newBranch, .linear: options.append(.branchName)
        default: break
        }
      }
      options.append(.note)
      if setup?.command != nil {
        setupRows = setup?.runPolicy == "ask" ? [.setupRun, .setupSkip] : [.setupToggle]
        if agentCanWait { setupRows.append(.setupWait) }
      }
    }
    var result: [(Section, [Row])] = [(.location, takesMembers ? [.project, .runOn, .repos] : [.project, .runOn])]
    if repo?.connectionId != nil { result.append((.ssh, [.ssh])) }
    result += [(.start, [.start]), (.agent, [.agent]), (.options, options)]
    if optionsOpen, reusableBranch != nil {
      result.append((.branch, reuseBranch ? [.reuseBranch] : [.reuseBranch, .newBranchName]))
    }
    if !setupRows.isEmpty { result.append((.setup, setupRows)) }
    return result
  }

  /// The host can check out several repositories for one workspace, and the project is on the host itself.
  private var takesMembers: Bool {
    guard let repo, repo.connectionId == nil, ["", "local"].contains(repo.executionHostId ?? "") else { return false }
    return session.status?.supports(HostCapability.taskFolders) == true
  }

  /// The picked source already says where the project's own repository starts.
  private var sourceHasBase: Bool {
    switch start {
    case .branch: true
    case .workItem(let item), .gitlab(let item): item.kind == .pr
    default: false
    }
  }

  private func openMembers() {
    guard let repo else { return }
    push(
      ProjectMembersViewController(
        session: session, repo: repo, choices: memberChoices[repo.id], anchorHasBase: sourceHasBase
      ) { [weak self] choices in
        self?.memberChoices[repo.id] = choices
        self?.refresh()
      }, large: true)
  }

  private func refresh() {
    title = String(localized: "components.newWorktreeFormSheet.newWorkspace", defaultValue: "New workspace")
    var configuration = createButton.configuration
    configuration?.title =
      sshGated
      ? String(localized: "components.newWorktreeFormSheet.connectTarget", defaultValue: "Connect target")
      : String(localized: "components.newWorktreeFormSheet.create", defaultValue: "Create")
    configuration?.showsActivityIndicator = creating
    createButton.configuration = configuration
    createButton.isEnabled = repo != nil && !creating && !sshGated && (group != nil || agentCheck != .pending)
    navigationItem.leftBarButtonItem?.isEnabled = !creating
    if repo != nil || !sections.isEmpty {
      contentUnavailableConfiguration = nil
    } else {
      var content = session.hasLiveWorktrees ? UIContentUnavailableConfiguration.empty() : .loading()
      content.text =
        session.hasLiveWorktrees
        ? String(localized: "components.newWorktreeFormSheet.noProjectsFound", defaultValue: "No projects found")
        : String(localized: "components.newWorktreeFormSheet.loadingProjects", defaultValue: "Loading projects…")
      contentUnavailableConfiguration = content
    }
    errorLabel.text = errorText
    errorLabel.isHidden = errorText == nil
    tableView.reloadData()
  }

  /// The SSH targets' names, the sources and trusted scripts this desktop has, then what the picked project needs.
  private func loadTargets() {
    let api = session.api
    Task {
      async let labels = api.sshTargetLabels()
      async let gitlab = api.gitlabAvailable()
      async let linear = try? api.linearAccount()
      async let jira = try? api.jiraAccount()
      async let trusted = api.orcaHookTrust()
      let settings = await api.newWorkspaceSettings()
      if choosesProject, !touched, name.isEmpty, start == .name, group == nil, let repo,
        let preferred = settings.preferred(over: repo, among: session.repos)
      {
        select(preferred)
      }
      let shown = settings.providers
      let (sshLabels, gitlabInstalled, linearAccount, jiraAccount, trust) = await (labels, gitlab, linear, jira, trusted)
      self.sshLabels = sshLabels
      self.trust = trust
      availability = WorkspaceSourceAvailability(
        tasksSupported: session.status?.supports(HostCapability.tasks) ?? true, github: shown.contains(.github),
        gitlab: gitlabInstalled && shown.contains(.gitlab), linear: linearAccount?.connected == true && shown.contains(.linear),
        jira: jiraAccount?.connected == true && shown.contains(.jira),
        linearWorkspaceId: linearAccount?.selectedWorkspaceId, jiraSites: jiraAccount?.sites ?? [],
        jiraSiteId: jiraAccount?.selection)
      tableView.reloadData()
    }
    loadRepoState()
  }

  /// The picked project's agents, setup script and SSH connection.
  private func loadRepoState() {
    loadAgents()
    loadSetup()
    loadSSH()
  }

  /// use-new-workspace-agents.ts: the agents installed where the project runs. A check that fails still offers every
  /// agent that is turned on, and can be tried again.
  private func loadAgents() {
    guard let repo, agentsFor != repo.id, !sshGated else { return }
    agentsFor = repo.id
    agentCheck = .pending
    refresh()
    let api = session.api
    Task {
      async let detectedReply = try? api.detectAgents(for: repo)
      async let policyReply = api.agentLaunchPolicy()
      let (detected, policy) = await (detectedReply, policyReply)
      guard agentsFor == repo.id else { return }
      agentCheck = detected == nil ? .failed : .done
      let disabled = policy?.disabled ?? []
      // Detected and turned on, in the official order; a blank terminal is always offered last.
      let available = Self.agentOrder.filter { id in
        !disabled.contains(id) && (detected.map { $0.contains(id) } ?? true)
      }
      agentChoices = available.map(Self.agentChoice) + [.blank]
      // The desktop's quick-create pick: its default when that one is here, else the first one found.
      let preferred: Agent =
        if policy?.defaultAgent == "blank" {
          .blank
        } else if let id = policy?.defaultAgent, available.contains(id) {
          Self.agentChoice(id)
        } else {
          available.first.map(Self.agentChoice) ?? .blank
        }
      if !agentOverridden || !agentChoices.contains(agent) {
        agent = preferred
        agentOverridden = false
      }
      refresh()
    }
  }

  /// use-new-workspace-setup-script.ts: the command, where it comes from and the project's run policy. A script that
  /// asks every time opens Options so the choice is seen.
  private func loadSetup() {
    guard let repo, setupFor != repo.id else { return }
    setupFor = repo.id
    setup = nil
    setupChoice = nil
    runSetup = true
    agentWaits = nil
    retiredNames = []
    let api = session.api
    let repoId = repo.id
    let isGit = !repo.isFolder
    Task {
      if isGit { await api.prefetchCreateBase(repoId: repoId, baseBranch: nil) }
    }
    Task {
      let names = await api.retiredNames(repoId: repoId)
      if setupFor == repoId { retiredNames = names }
    }
    Task {
      let hooks = try? await api.setupHooks(repoId: repoId)
      guard setupFor == repoId else { return }
      setup = hooks
      runSetup = hooks?.runPolicy != "skip-by-default"
      if hooks?.command != nil, hooks?.runPolicy == "ask" { optionsOpen = true }
      refresh()
    }
  }

  /// use-new-workspace-execution-target.ts: an SSH project's connection, read when it is picked.
  private func loadSSH() {
    guard let repo else { return }
    guard let targetId = repo.connectionId else {
      ssh = nil
      sshFor = nil
      return
    }
    guard sshFor != targetId else { return }
    sshFor = targetId
    ssh = nil
    let api = session.api
    Task {
      let state: SSHConnectionState
      do {
        state = try await api.sshState(targetId: targetId)
      } catch {
        state = SSHConnectionState(
          status: "error",
          error: Self.message(
            error,
            or: String(
              localized: "newWorkspace.errors.sshStateReadFailed", defaultValue: "Failed to read SSH connection state.")))
      }
      guard sshFor == targetId else { return }
      ssh = state
      refresh()
      loadAgents()
    }
  }

  private func connectSSH() {
    guard let targetId = repo?.connectionId, !connecting else { return }
    connectingTargets.insert(targetId)
    ssh = SSHConnectionState(status: "connecting")
    refresh()
    let api = session.api
    Task {
      let state: SSHConnectionState
      do {
        state = try await api.connectSSH(targetId: targetId)
      } catch {
        state = SSHConnectionState(
          status: "error",
          error: Self.message(
            error,
            or: String(
              localized: "newWorkspace.errors.sshConnectFailed", defaultValue: "Failed to connect to SSH repository.")))
      }
      connectingTargets.remove(targetId)
      guard sshFor == targetId else { return }
      ssh = state
      refresh()
      loadAgents()
    }
  }

  override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
    (cell as? StartFieldCell)?.unclip()
  }

  // MARK: Footer

  private func makeFooter() -> UIView {
    var configuration = UIButton.Configuration.prominentGlass()
    configuration.baseBackgroundColor = Palette.textPrimary
    configuration.baseForegroundColor = Palette.bgBase
    configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
      var attributes = attributes
      attributes.font = .systemFont(ofSize: 15, weight: .semibold)
      return attributes
    }
    createButton.configuration = configuration
    createButton.addAction(UIAction { [weak self] _ in self?.create() }, for: .primaryActionTriggered)
    createButton.translatesAutoresizingMaskIntoConstraints = false
    errorLabel.font = .systemFont(ofSize: 13)
    errorLabel.textColor = Palette.statusRed
    errorLabel.numberOfLines = 0
    errorLabel.isHidden = true

    let stack = UIStackView(arrangedSubviews: [errorLabel, createButton])
    stack.axis = .vertical
    stack.spacing = Spacing.md
    stack.isLayoutMarginsRelativeArrangement = true
    stack.directionalLayoutMargins = .init(top: Spacing.xl, leading: Spacing.lg + 4, bottom: Spacing.lg, trailing: Spacing.lg + 4)
    createButton.heightAnchor.constraint(equalToConstant: 48).isActive = true
    return stack
  }

  // MARK: Create

  /// The request for what the form holds, before its setup is settled.
  private func makeRequest(repo: Repo) -> WorkspaceCreateRequest {
    let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let branch = branchName.trimmingCharacters(in: .whitespacesAndNewlines)
    let agentId = agent.id
    let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
    // A source's own name stands until the user types another (workspace-create-params.ts).
    let auto = nameAutoManaged || typed.isEmpty
    func sourced(_ repoId: String, _ named: (seed: String, display: String), _ source: WorkspaceCreateRequest.Source)
      -> WorkspaceCreateRequest
    {
      WorkspaceCreateRequest(
        repoId: repoId, name: typed.isEmpty ? named.seed : typed, displayName: auto ? named.display : typed,
        nameWasGenerated: auto, source: source, agent: agentId, note: note, base: base)
    }
    switch start {
    case .name:
      // No name typed: a sea creature, as the desktop names one.
      let generated = typed.isEmpty
      let baseName =
        generated ? WorkspaceNames.suggested(
            taken: session.worktrees.map { ($0.path as NSString).lastPathComponent } + retiredNames) : typed
      return WorkspaceCreateRequest(
        repoId: repo.id, name: baseName, displayName: generated ? nil : typed, nameWasGenerated: generated,
        branchName: branch, agent: agentId, note: note)
    case .workItem(let item):
      return sourced(
        item.repoId, WorkspaceSourceName.hosted(title: item.title, number: item.number, kind: item.kind.rawValue),
        .workItem(item))
    case .gitlab(let item):
      return sourced(
        item.repoId,
        WorkspaceSourceName.hosted(title: item.title, number: item.number, kind: item.kind == .pr ? "mr" : "issue"),
        .gitlab(item))
    case .linear(let issue):
      var request = sourced(
        repo.id, WorkspaceSourceName.identified(identifier: issue.identifier, title: issue.title), .linear(issue))
      request.branchName = isGit ? branch : nil
      return request
    case .jira(let issue):
      return sourced(repo.id, WorkspaceSourceName.identified(identifier: issue.identifier, title: issue.title), .jira(issue))
    case .branch(let ref):
      let reuse = ref.canReuse && reuseBranch
      return WorkspaceCreateRequest(
        repoId: repo.id, name: typed.isEmpty ? (branch.isEmpty ? ref.localBranchName : branch) : typed,
        displayName: auto ? nil : typed, nameWasGenerated: false,
        source: .branch(refName: ref.refName, localName: ref.localBranchName, reuse: reuse),
        branchName: reuse ? nil : branch, agent: agentId, note: note)
    case .newBranch(let newBranch):
      return WorkspaceCreateRequest(
        repoId: repo.id, name: branch.isEmpty ? newBranch : branch, displayName: typed.isEmpty ? nil : typed,
        nameWasGenerated: false, source: .newBranch, agent: agentId, note: note)
    }
  }

  /// use-new-workspace-create-submit.ts: connect first, resolve a pull or merge request's head, settle the setup
  /// script (asking when it isn't trusted), then create with retries for a taken name.
  /// The group's folder as a workspace: no branch, note or setup to choose.
  private func create(in group: ProjectGroup) {
    guard !creating else { return }
    view.endEditing(true)
    creating = true
    errorText = nil
    refresh()
    let api = session.api
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let agent = groupTakesAgent ? agent.id : nil
    Task {
      do {
        let result = try await api.createGroupWorkspace(groupId: group.id, name: name, agent: agent, chatOptions: session.newChatOptions(agent))
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        var notices = [result.warning].compactMap { $0 }
        if result.setupMismatch != nil {
          notices.append(
            String(
              localized: "newWorkspace.groupSetupSkipped",
              defaultValue: "Setup didn’t run because this group’s setup isn’t approved on that computer yet."))
        }
        await finishCreated(result.worktreeId, sent: note, notice: notices.isEmpty ? nil : notices.joined(separator: " "))
      } catch {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        creating = false
        errorText =
          error as? WorkspaceCreateFailure == .refused("")
          ? String(
            localized: "newWorkspace.groupCreateUnconfirmed",
            defaultValue: "The computer didn’t say which workspace it made. Check your workspaces before creating another.")
          : Self.createFailure(error)
        refresh()
        if error as? WorkspaceCreateFailure == .uncertain { await session.refresh() }
      }
    }
  }

  private func create(approval: SetupApproval? = nil) {
    if let group { return create(in: group) }
    guard let repo, !creating else { return }
    view.endEditing(true)
    if sshGated {
      errorText = String(
        format: String(
          localized: "newWorkspace.errors.connectBeforeCreate",
          defaultValue: "Connect %1$@ before creating a workspace."), repo.displayName)
      refresh()
      return
    }
    var decision = approval?.decision ?? "inherit"
    if approval == nil, let setup, setup.command != nil {
      if setup.runPolicy == "ask" {
        guard let setupChoice else {
          errorText = String(
            localized: "newWorkspace.errors.chooseSetupScript", defaultValue: "Choose whether to run the setup script.")
          optionsOpen = true
          refresh()
          return
        }
        decision = setupChoice
      } else {
        decision = runSetup ? "run" : "skip"
      }
    }
    creating = true
    errorText = nil
    refresh()
    let api = session.api
    let start = start
    Task {
      do {
        if let id = agent.id, await api.agentLaunchPolicy()?.disabled.contains(id) == true {
          agentsFor = nil
          loadAgents()
          throw TaskMessage(
            String(
              localized: "newWorkspace.errors.selectedAgentDisabled",
              defaultValue: "Selected agent is disabled. Choose an enabled agent before creating."))
        }
        // A pull or merge request starts from its head; resolved now if the pick's read hasn't landed. Without it the
        // workspace would start from the default branch, so a failure stops the create.
        if base == nil, let hosted = Self.hostedRequest(start) {
          do {
            base = try await api.resolveBase(for: hosted.item, gitlab: hosted.gitlab)
          } catch {
            throw TaskMessage(Self.baseFailure(error))
          }
        }
        var request = makeRequest(repo: repo)
        request.parentWorkspace = parentWorkspace?.workspaceId
        request.setupDecision = decision
        // A work item can land in another project, whose repositories weren't the ones shown.
        if takesMembers, request.repoId == repo.id,
          let picked = memberChoices[repo.id]?.request(anchorHasBase: sourceHasBase)
        {
          request.memberIds = picked.ids
          request.memberBases = picked.bases
        }
        // Setup is checked for the project the create lands in, which a work item may not share.
        guard let setupRepo = session.repos.first(where: { $0.id == request.repoId }) ?? (request.repoId == repo.id ? repo : nil)
        else {
          throw TaskMessage(
            String(
              localized: "newWorkspace.errors.projectUnavailableOnHost",
              defaultValue: "This item's project isn't available on this host."))
        }
        if let approval {
          request.approvedSetupHash = approval.hash
        } else if needsTrustCheck(sameRepo: setupRepo.id == repo.id, decision: decision) {
          switch try await settleTrust(setupRepo, request: request) {
          case .approved(let hash): request.approvedSetupHash = hash
          case .ask(let prompt):
            creating = false
            refresh()
            askTrust(prompt) { run, alwaysTrust in
              // Repo-wide trust runs whatever comes; a version approval pins what was shown.
              self.navigationController?.popViewController(animated: true)
              self.create(
                approval: SetupApproval(
                  decision: run ? "run" : "skip",
                  hash: run && !(alwaysTrust && !prompt.versionOnly) ? prompt.script.contentHash : nil))
            }
            return
          }
        }
        if agentCanWait, setupRepo.id == repo.id, let agentWaits, agentWaits != setupRepo.agentWaitsForSetup {
          do {
            try await api.setAgentWaitsForSetup(agentWaits, repoId: repo.id)
          } catch {
            throw TaskMessage(
              String(
                localized: "components.newWorkspaceSetupScriptField.waitForSetupSaveFailed",
                defaultValue: "Failed to save setup startup behavior."))
          }
        }
        let result = try await api.createWorkspace(
          request, support: createSupport, chatOptions: session.newChatOptions(request.agent))
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        // A chat holds its unsent text on the phone; the desktop only fills a terminal's.
        if let chat = result.chatSessionId, let draft = request.draftPrompt {
          ChatDraftStore.save(chat, text: draft, attachments: [])
        }
        if let mismatch = result.setupMismatch {
          // The host skipped setup: the created branch's differs from the one approved. Ask before running it there.
          creating = false
          refresh()
          let prompt = SetupHookTrustViewController.Prompt(
            repoId: setupRepo.id, repoName: setupRepo.displayName, script: mismatch,
            previouslyApproved: trust.wasPreviouslyApproved(repoId: setupRepo.id),
            versionOnly: hostCount(setupRepo.id) > 1, createdBranch: true)
          askTrust(prompt) { run, _ in
            Task {
              // Declining leaves the workspace as it is; either way it opens.
              var notice = result.warning
              if run {
                let outcome = await api.runReviewedSetup(
                  worktreeId: result.worktreeId, contentHash: mismatch.contentHash, status: self.session.status)
                notice = Self.setupNotice(outcome) ?? notice
              }
              await self.finishCreated(result.worktreeId, sent: request.note, notice: notice)
            }
          }
          return
        }
        await finishCreated(result.worktreeId, sent: request.note, notice: result.warning)
      } catch {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        creating = false
        errorText = Self.createFailure(error)
        refresh()
        // The workspace may be in the list already.
        if error as? WorkspaceCreateFailure == .uncertain { await session.refresh() }
      }
    }
  }

  private static func message(_ error: Error, or fallback: String) -> String {
    let text = TasksViewController.message(error).trimmingCharacters(in: .whitespaces)
    return text.isEmpty ? fallback : text
  }

  private static func baseFailure(_ error: Error) -> String {
    message(
      error, or: String(localized: "tasks.composerSource.baseFailed", defaultValue: "Failed to resolve base branch."))
  }

  static func createFailure(_ error: Error) -> String {
    let failed = String(localized: "tasks.worktreeCreateRetry.createFailed", defaultValue: "Failed to create workspace")
    switch error as? WorkspaceCreateFailure {
    case .refused(let text): return text.isEmpty ? failed : text
    case .uncertain:
      return String(
        localized: "components.newWorkspaceCreateSubmit.uncertainCreate",
        defaultValue: "This workspace may have been created. Check your workspaces before creating another.")
    case .busy:
      return String(
        localized: "tasks.worktreeCreateRetry.hostBusy", defaultValue: "This host is busy — try again shortly.")
    case .branchNeedsNewerHost: return branchNeedsNewerHost
    case nil: return message(error, or: failed)
    }
  }

  private static var branchNeedsNewerHost: String {
    String(
      localized: "components.newWorktreeFormSheet.branchChoiceNeedsNewerOrca",
      defaultValue: "Choosing a branch needs a newer version.")
  }

  private static func setupNotice(_ outcome: HostAPI.ApprovedSetupOutcome) -> String? {
    switch outcome {
    case .started: nil
    case .changedAgain:
      String(
        localized: "newWorkspace.createdSetupReview.changedAgain",
        defaultValue: "Setup didn't run: this workspace's orca.yaml changed again since you reviewed it.")
    case .needsNewerHost:
      String(
        localized: "newWorkspace.createdSetupReview.hostUnsupported",
        defaultValue: "Approved. Update Orca on the workspace host to run setup for an existing workspace.")
    case .failed:
      String(localized: "newWorkspace.createdSetupReview.runFailed", defaultValue: "Could not start setup.")
    }
  }

  /// createSetupNeedsTrustCheck: setup that may run is checked; one landing in another project is checked unless
  /// skipped, as the picked project's policy says nothing about it.
  private func needsTrustCheck(sameRepo: Bool, decision: String) -> Bool {
    guard sameRepo else { return decision != "skip" }
    return decision == "run" || (decision == "inherit" && setup?.runPolicy != "skip-by-default")
  }

  private func hostCount(_ repoId: String) -> Int { session.repos.filter { $0.id == repoId }.count }

  private enum TrustOutcome {
    case approved(String?)
    case ask(SetupHookTrustViewController.Prompt)
  }

  /// resolveCreateSetupApproval: trusted projects run without asking; otherwise the setup of the ref the create
  /// checks out is read, and a version not approved before is asked about.
  private func settleTrust(_ setupRepo: Repo, request: WorkspaceCreateRequest) async throws -> TrustOutcome {
    let hosts = hostCount(setupRepo.id)
    // Read again: an approval made on the desktop since the form opened counts.
    trust = await session.api.orcaHookTrust()
    if trust.isRepoTrusted(repoId: setupRepo.id, hostsWithRepo: hosts) { return .approved(nil) }
    let source: SetupCreateSource
    switch request.source {
    case .branch(let refName, let localName, let reuse):
      source = reuse ? .branch(ref: localName, baseBranch: refName) : .base(baseBranch: refName)
    default: source = .base(baseBranch: request.base?.baseBranch)
    }
    let hooks = try await session.api.setupHooks(repoId: setupRepo.id, createSource: source)
    guard let script = hooks.trust else {
      // Approving no shared setup pins empty content, so setup the created branch adds is asked about.
      return .approved(hooks.readsSetupConfig ? OrcaHookTrust.emptyContentHash : nil)
    }
    if trust.isApproved(repoId: setupRepo.id, contentHash: script.contentHash) { return .approved(script.contentHash) }
    return .ask(
      SetupHookTrustViewController.Prompt(
        repoId: setupRepo.id, repoName: setupRepo.displayName, script: script,
        previouslyApproved: trust.wasPreviouslyApproved(repoId: setupRepo.id), versionOnly: hosts > 1,
        createdBranch: false))
  }

  /// Shows the trust prompt. An approval is saved to the desktop (`ui.set`) before `onAnswer` runs; Don't run goes
  /// straight to it. A save that fails returns to the form saying why.
  private func askTrust(
    _ prompt: SetupHookTrustViewController.Prompt, onAnswer: @escaping (_ run: Bool, _ alwaysTrust: Bool) -> Void
  ) {
    let api = session.api
    let controller = SetupHookTrustViewController(prompt: prompt) { [weak self] run, alwaysTrust in
      guard let self else { return }
      guard run else {
        onAnswer(false, false)
        return
      }
      // Run once stores nothing unless the id is on several hosts; Always trust stores repo trust.
      Task {
        do {
          if prompt.versionOnly {
            self.trust = try await api.approveHook(repoId: prompt.repoId, contentHash: prompt.script.contentHash)
          }
          if alwaysTrust { self.trust = try await api.approveHook(repoId: prompt.repoId, contentHash: nil) }
          onAnswer(true, alwaysTrust)
        } catch {
          self.errorText = TasksViewController.message(error)
          self.navigationController?.popViewController(animated: true)
          self.refresh()
        }
      }
    }
    push(controller, large: true)
  }

  private func finishCreated(_ worktreeId: String, sent: String?, notice: String?) async {
    // The kept note was sent; one typed since stays.
    if note.trimmingCharacters(in: .whitespacesAndNewlines) == (sent ?? "") { note = "" }
    await session.refresh()
    dismiss(animated: true) {
      if let anywhere = self.onCreatedAnywhere { anywhere(self.session, worktreeId) } else { self.onCreated(worktreeId) }
      if let notice { Toast.shared.show(notice, lines: 4) }
    }
  }

  // MARK: Pickers

  /// The projects, one per project however many hosts it is on.
  private var projects: [Repo] {
    var seen = Set<String>()
    return session.repos.filter { !$0.isHidden || $0.id == repo?.id }.filter { seen.insert($0.projectKey).inserted }
  }

  /// The desktop's other hosts that take a workspace now, with their projects: the servers behind it, and from one of
  /// those the desktop itself.
  private var elsewhere: [(session: HostSession, repo: Repo)] {
    guard onCreatedAnywhere != nil else { return [] }
    let computer = session.computer ?? session
    let servers = HostServers.shown(computer).compactMap { $0.relay == .ready ? computer.session(forServer: $0.id) : nil }
    return ([computer] + servers).filter { $0 !== session }.flatMap { other in
      other.repos.filter { !$0.isHidden }.map { (other, $0) }
    }
  }

  /// The form for a project of another host: what was typed goes along, what was picked on this one doesn't.
  private func move(to other: HostSession, _ repo: Repo) {
    let next = NewWorkspaceViewController(session: other, projects: [repo], onCreated: onCreated, onCreatedAnywhere: onCreatedAnywhere)
    if !nameAutoManaged { next.name = name }
    if !note.isEmpty {
      next.note = note
      next.optionsOpen = true
      note = ""
    }
    creationFooter.removeFromSuperview()
    navigationController?.setViewControllers([next], animated: false)
  }

  /// The hosts the picked project is on.
  private var runTargets: [Repo] {
    guard let repo else { return [] }
    var seen = Set<String>()
    return session.repos.filter { $0.projectKey == repo.projectKey && seen.insert($0.connectionId ?? "").inserted }
  }

  /// Named like the host list's badge: the desktop itself by its platform, an SSH target by its name.
  private func runTargetLabel(_ repo: Repo?) -> String {
    if let server = session.server { return server.label }
    if let connectionId = repo?.connectionId { return sshLabels[connectionId] ?? connectionId }
    return HostServers.desktopLabel(session)
  }

  private func select(_ next: ProjectGroup) {
    group = next
    errorText = nil
    clearSource()
  }

  private func select(_ next: Repo) {
    let leavesGroup = group != nil
    group = nil
    guard next.id != repo?.id else { return leavesGroup ? refresh() : () }
    repo = next
    // A source belongs to its project; a new project starts from a name again.
    clearSource(reload: false)
    loadRepoState()
  }

  /// A project added from here is the one the form makes a workspace in.
  private func openAddProject(_ choice: AddProjectViewController.Choice? = nil) {
    let added: (Repo) -> Void = { [weak self] repo in
      guard let self else { return }
      self.select(repo)
      self.navigationController?.popToViewController(self, animated: true)
    }
    push(
      choice?.page(session: session, onAdded: added) ?? AddProjectViewController(session: session, onAdded: added), large: true)
  }

  override func updateProperties() {
    super.updateProperties()
    // Projects the host lists after the form opened.
    let first = session.repos.first { !$0.isHidden }
    let state = (session.hasLiveWorktrees, session.status?.capabilities.count)
    guard repo == nil else { return }
    if let first { select(first) }
    if first != nil || state != emptyState {
      emptyState = state
      refresh()
    }
  }

  private var emptyState: (Bool, Int?) = (false, nil)

  private func openProjects() {
    let projects = projects
    let groups =
      AddProjectViewController.isOffered(by: session) && parentWorkspace == nil && initialStart == nil
      ? session.projectGroups.filter { $0.parentPath?.isEmpty == false } : []
    // A project that is here too is reached from Run on.
    var seen = Set(projects.map(\.projectKey))
    let others = elsewhere.filter { seen.insert($0.repo.projectKey).inserted }
    let choices =
      projects.map { project in
        ChoiceListViewController.Choice(
          title: project.displayName, subtitle: project.slug, image: Self.dot(project.badgeColor),
          selected: group == nil && project.projectKey == repo?.projectKey)
      }
      + groups.map { group in
        ChoiceListViewController.Choice(
          title: group.name,
          subtitle: String.localizedStringWithFormat(
            String(localized: "newWorkspace.groupProjects", defaultValue: "Group · %lld projects"),
            session.repos.count { $0.groupId == group.id && !$0.isHidden }),
          image: Lucide.folders.image(size: 18), selected: group.id == self.group?.id)
      }
      + others.map { other in
        ChoiceListViewController.Choice(
          title: other.repo.displayName,
          subtitle: [other.session.server?.label ?? HostServers.desktopLabel(other.session), other.repo.slug].compactMap { $0 }
            .joined(separator: " · "),
          image: Self.dot(other.repo.badgeColor), selected: false)
      }
    push(
      ChoiceListViewController(
        title: String(localized: "components.newWorktreeModalDrawers.project", defaultValue: "Project"),
        choices: choices,
        action: AddProjectViewController.isOffered(by: session)
          ? (
            String(localized: "components.newWorktreeModalDrawers.addProject", defaultValue: "Add project…"),
            { [weak self] in self?.openAddProject() }
          ) : nil
      ) { [weak self] index in
        if index < projects.count {
          self?.select(projects[index])
        } else if index < projects.count + groups.count {
          self?.select(groups[index - projects.count])
        } else {
          let other = others[index - projects.count - groups.count]
          self?.move(to: other.session, other.repo)
        }
      })
  }

  private func openRunTargets() {
    let targets = runTargets
    let others = elsewhere.filter { $0.repo.projectKey == repo?.projectKey }
    let choices = targets.map { target in
      ChoiceListViewController.Choice(
        title: runTargetLabel(target), subtitle: target.path, image: Self.hostIcon(target), selected: target.id == repo?.id)
    }
      + others.map { other in
        ChoiceListViewController.Choice(
          title: other.session.server?.label ?? HostServers.desktopLabel(other.session), subtitle: other.repo.path,
          image: other.session.server == nil ? Self.hostIcon(other.repo) : Lucide.server.image(size: 18), selected: false)
      }
    push(
      ChoiceListViewController(
        title: String(localized: "components.newWorktreeModalDrawers.runOn", defaultValue: "Run on"), choices: choices
      ) { [weak self] index in
        if index < targets.count {
          self?.select(targets[index])
        } else {
          self?.move(to: others[index - targets.count].session, others[index - targets.count].repo)
        }
      })
  }

  private func openAgents() {
    let agents = agentChoices
    let choices = agents.map { choice in
      ChoiceListViewController.Choice(title: choice.title, image: choice.image, selected: choice == agent)
    }
    push(
      ChoiceListViewController(
        title: String(localized: "components.newWorktreeModalDrawers.agent", defaultValue: "Agent"), choices: choices
      ) { [weak self] index in
        self?.agent = agents[index]
        self?.agentOverridden = true
      })
  }

  private func openSource() {
    guard let repo else { return }
    errorText = nil
    let picker = WorkspaceSourcePickerViewController(
      session: session, repo: repo, name: name, availability: availability, repoReady: !sshGated,
      onName: { [weak self] text in
        guard let self else { return }
        self.name = text
      },
      onPick: { [weak self] start, seededName in self?.pick(start, seededName: seededName) },
      onSwitchRepo: { [weak self] target, item in
        guard let self else { return }
        self.select(target)
        self.pick(.workItem(item), seededName: WorkspaceSourceName.hosted(title: item.title, number: item.number, kind: item.kind.rawValue).seed)
      })
    push(picker, large: true)
  }

  /// A picked source names the workspace unless the user has; what was typed to find it doesn't count. A pull or merge
  /// request's head is read now, so create starts from it.
  private func pick(_ next: WorkspaceStart, seededName: String?) {
    let typedOwnName = start != .name && !name.isEmpty && !nameAutoManaged
    start = next
    if let seededName, !typedOwnName {
      name = seededName
      autoName = next == .name ? nil : seededName
    }
    base = nil
    baseTask?.cancel()
    reuseBranch = true
    if case .linear(let issue) = next { branchName = issue.branchName ?? "" } else { branchName = "" }
    // Opening the branch itself and starting a new one read alike in Start from; Options says which.
    if reusableBranch != nil { optionsOpen = true }
    let api = session.api
    guard let hosted = Self.hostedRequest(next) else {
      prefetchBase()
      return
    }
    baseTask = Task { [weak self] in
      do {
        let resolved = try await api.resolveBase(for: hosted.item, gitlab: hosted.gitlab)
        guard !Task.isCancelled, let self, self.start == next else { return }
        self.base = resolved
        self.refresh()
        self.prefetchBase()
      } catch {
        guard !Task.isCancelled, let self, self.start == next else { return }
        self.errorText = Self.baseFailure(error)
        self.refresh()
      }
    }
  }

  private static func hostedRequest(_ start: WorkspaceStart) -> (item: GitHubWorkItem, gitlab: Bool)? {
    switch start {
    case .workItem(let item) where item.kind == .pr: (item, false)
    case .gitlab(let item) where item.kind == .pr: (item, true)
    default: nil
    }
  }

  private func prefetchBase() {
    guard let repo, isGit, !sshGated else { return }
    var ref = base?.baseBranch
    if case .branch(let branch) = start {
      if branch.canReuse && reuseBranch { return }
      ref = branch.refName
    }
    guard let ref else { return }
    let api = session.api
    Task { await api.prefetchCreateBase(repoId: repo.id, baseBranch: ref) }
  }

  private func clearSource(reload: Bool = true) {
    if nameAutoManaged { name = "" }
    autoName = nil
    start = .name
    base = nil
    branchName = ""
    reuseBranch = true
    baseTask?.cancel()
    if reload { refresh() }
  }

  private func push(_ controller: UIViewController, large: Bool = false) {
    touched = true
    view.endEditing(true)
    if large, let sheet = navigationController?.sheetPresentationController {
      sheet.animateChanges { sheet.selectedDetentIdentifier = .large }
    }
    navigationController?.pushViewController(controller, animated: true)
  }

  static func dot(_ hex: String?) -> UIImage {
    let color = hex.flatMap(UIColor.init(cssHex:)) ?? UIColor(hex: 0x737373)
    return UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { _ in
      color.setFill()
      UIBezierPath(ovalIn: CGRect(x: 5, y: 5, width: 10, height: 10)).fill()
    }
  }

  static func hostIcon(_ repo: Repo?) -> UIImage {
    (repo?.connectionId == nil ? Lucide.monitor : Lucide.server).image(size: 18)
      .withTintColor(Palette.textMuted, renderingMode: .alwaysOriginal)
  }

  /// tasks.workspaceSshGate labels.
  private static func sshStatusLabel(_ status: String?) -> String {
    switch status {
    case "connected": String(localized: "tasks.workspaceSshGate.connected", defaultValue: "Connected")
    case "connecting": String(localized: "tasks.workspaceSshGate.connecting", defaultValue: "Connecting")
    case "deploying-relay": String(localized: "tasks.workspaceSshGate.deployingRelay", defaultValue: "Deploying relay")
    case "reconnecting": String(localized: "tasks.workspaceSshGate.reconnecting", defaultValue: "Reconnecting")
    case "auth-failed":
      String(localized: "tasks.workspaceSshGate.authenticationFailed", defaultValue: "Authentication failed")
    case "reconnection-failed": String(localized: "tasks.workspaceSshGate.reconnectFailed", defaultValue: "Reconnect failed")
    case "error": String(localized: "tasks.workspaceSshGate.connectionFailed", defaultValue: "Connection failed")
    default: String(localized: "tasks.workspaceSshGate.disconnected", defaultValue: "Disconnected")
    }
  }

  // MARK: Table

  override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    sections[section].rows.count
  }

  override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
    let header = tableView.dequeueReusableHeaderFooterView(withIdentifier: "header") as? FormSectionHeader
    switch sections[section].section {
    case .addProject:
      header?.show(String(localized: "components.newWorktreeFormSheet.noProjectsYet", defaultValue: "No projects yet"))
    case .location:
      header?.show(String(localized: "components.newWorktreeProjectTargetFields.where", defaultValue: "Where"))
    case .ssh:
      header?.show(String(localized: "components.newWorkspaceSshConnectionField.label", defaultValue: "SSH Connection"))
    case .start:
      header?.show(
        isGit && group == nil
          ? String(localized: "components.newWorktreeFormSheet.startFrom", defaultValue: "Start from")
          : String(localized: "components.newWorktreeFormSheet.workspaceName", defaultValue: "Workspace name"),
        trailing: String(localized: "components.smartWorkspaceSourceField.optionalLabel", defaultValue: "Optional"))
    case .agent:
      header?.show(String(localized: "components.newWorktreeFormSheet.agent", defaultValue: "Agent"))
    case .options:
      header?.show(
        String(localized: "components.newWorktreeFormSheet.options", defaultValue: "Options"), expanded: optionsOpen
      ) { [weak self] in
        guard let self else { return }
        self.optionsOpen.toggle()
        self.tableView.reloadData()
      }
    case .branch:
      header?.show(String(localized: "workspace.branchChoice.title", defaultValue: "Branch for this worktree"))
    case .setup:
      header?.show(
        String(localized: "components.newWorkspaceSetupScriptField.label", defaultValue: "Setup script"),
        trailing: setup?.source == "orca.yaml" ? "orca.yaml" : nil)
    }
    return header
  }

  /// What a section adds below its rows: why SSH failed, what a picked source brings with it, what the branch choice does.
  private func note(for section: Section) -> String? {
    switch section {
    case .ssh:
      let recovery = String(
        localized: "components.newWorkspaceSshConnectionField.serverRecovery",
        defaultValue: "Its server needs recovering from the desktop: Settings → SSH hosts → Recover server.")
      let lines = [ssh?.error, ssh?.needsServerRecovery == true ? recovery : nil].compactMap(\.self)
      return lines.isEmpty ? nil : lines.joined(separator: "\n")
    case .start:
      if base?.forkMayRefusePush == true {
        return String(
          localized: "tasks.composerSource.forkPushWarning",
          defaultValue:
            "This PR has \"Allow edits from maintainers\" off; pushing to the fork may be rejected by GitHub.")
      }
      if isGit, case .branch(let ref) = start {
        let support = createSupport
        return (ref.canReuse && reuseBranch ? support.openBranch : support.branchOff) ? nil : Self.branchNeedsNewerHost
      }
      return nil
    case .branch:
      return reuseBranch
        ? String(localized: "workspace.branchChoice.existingHint", defaultValue: "New commits go on this branch.")
        : String(localized: "workspace.branchChoice.newHint", defaultValue: "Create a new local branch")
    default: return nil
    }
  }

  override func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
    note(for: sections[section].section) == nil ? .leastNonzeroMagnitude : UITableView.automaticDimension
  }

  override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
    note(for: sections[section].section)
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let row = sections[indexPath.section].rows[indexPath.row]
    switch row {
    case .start:
      let cell = tableView.dequeueReusableCell(withIdentifier: "start", for: indexPath) as! StartFieldCell
      cell.show(start, name: name, enabled: repo != nil && !sshGated) { [weak self] in
        self?.errorText = nil
        self?.clearSource()
      }
      return cell
    case .name, .branchName, .newBranchName, .note:
      let cell = tableView.dequeueReusableCell(withIdentifier: "field", for: indexPath) as! LabeledFieldCell
      switch row {
      case .name:
        cell.show(
          label: String(localized: "components.smartWorkspaceAdvancedFields.name", defaultValue: "Name"),
          placeholder: String(
            localized: "components.smartWorkspaceAdvancedFields.workspaceName", defaultValue: "Workspace name"),
          text: name
        ) { [weak self] text in
          self?.name = text
        }
      case .branchName:
        cell.show(
          label: String(localized: "components.smartWorkspaceAdvancedFields.branchName", defaultValue: "Branch name"),
          placeholder: String(
            localized: "components.smartWorkspaceAdvancedFields.derivedFromName", defaultValue: "Derived from name"),
          text: branchName
        ) { [weak self] text in self?.branchName = text }
      case .newBranchName:
        cell.show(
          label: String(localized: "workspace.branchChoice.newName", defaultValue: "New branch name"),
          placeholder: String(localized: "workspace.branchChoice.automaticName", defaultValue: "Automatic name"),
          text: branchName
        ) { [weak self] text in self?.branchName = text }
      default:
        cell.show(
          label: String(localized: "components.newWorktreeFormSheet.note", defaultValue: "Note"),
          placeholder: String(localized: "components.newWorktreeFormSheet.notePlaceholder", defaultValue: "Write a note"),
          text: note
        ) { [weak self] text in self?.note = text }
      }
      return cell
    default:
      break
    }
    let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
    var content = UIListContentConfiguration.valueCell()
    content.imageProperties.reservedLayoutSize = CGSize(width: 22, height: 22)
    content.secondaryTextProperties.color = Palette.textSecondary
    cell.accessoryType = .disclosureIndicator
    cell.accessoryView = nil
    cell.accessibilityLabel = nil
    cell.isUserInteractionEnabled = true
    var enabled = true
    switch row {
    case .addProject(let choice):
      content.text = choice.title
      content.image = choice.icon.image(size: 18)
      content.imageProperties.tintColor = Palette.textSecondary
    case .project:
      content.text = String(localized: "components.newWorktreeProjectTargetFields.project", defaultValue: "Project")
      content.secondaryText =
        group?.name ?? repo?.displayName
        ?? String(localized: "components.newWorktreeProjectTargetFields.selectProject", defaultValue: "Select a project")
      content.image = group != nil ? Lucide.folders.image(size: 18) : repo.map { Self.dot($0.badgeColor) }
    case .runOn:
      content.text = String(localized: "components.newWorktreeProjectTargetFields.runOn", defaultValue: "Run on")
      content.secondaryText =
        group.map { $0.connectionId.map { sshLabels[$0] ?? $0 } ?? runTargetLabel(nil) } ?? repo.map(runTargetLabel)
        ?? String(
          localized: "components.newWorktreeProjectTargetFields.selectRunTarget", defaultValue: "Select a run target")
      content.image = session.server == nil ? Self.hostIcon(group == nil ? repo : nil) : Lucide.server.image(size: 18)
      // A run target belongs to a project; until one is picked there is nothing to choose. A group has the one.
      enabled = repo != nil && group == nil
    case .repos:
      content.text = String(localized: "workspaceRepos.title", defaultValue: "Repos")
      content.secondaryText = repo.map { repo in
        let choices = memberChoices[repo.id]
        // Untouched, creating uses the project's own choice.
        guard let choices, !choices.members.isEmpty else {
          return String(localized: "workspaceRepos.defaults", defaultValue: "Project defaults")
        }
        return choices.count == choices.members.count ? "\(choices.count)" : "\(choices.count)/\(choices.members.count)"
      }
      content.image = Lucide.gitFork.image(size: 18)
    case .ssh:
      // NewWorkspaceSshConnectionField.tsx: a status dot, the project and its state, and Connect until connected.
      content = .subtitleCell()
      content.text = repo?.displayName
      content.secondaryText = Self.sshStatusLabel(ssh?.status)
      content.secondaryTextProperties.color = Palette.textSecondary
      let dotColor =
        ssh?.isConnected == true ? Palette.statusGreen : (connecting || ssh?.inProgress == true) ? Palette.statusAmber : Palette.textMuted
      content.image = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10)).image { _ in
        dotColor.setFill()
        UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 10, height: 10)).fill()
      }
      content.imageProperties.reservedLayoutSize = CGSize(width: 22, height: 22)
      cell.accessoryType = .none
      if ssh?.isConnected != true {
        let busy = connecting || ssh?.inProgress == true
        var configuration = UIButton.Configuration.glass()
        configuration.title =
          busy
          ? String(localized: "components.newWorkspaceSshConnectionField.connecting", defaultValue: "Connecting...")
          : String(localized: "components.newWorkspaceSshConnectionField.connect", defaultValue: "Connect")
        configuration.buttonSize = .small
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.connectSSH() })
        button.isEnabled = !busy
        button.sizeToFit()
        cell.accessoryView = button
      }
      cell.selectionStyle = .none
      cell.contentConfiguration = content
      return cell
    case .setupRun, .setupSkip:
      // An "ask" project: Run setup (showing the command) or Skip, one checked.
      content = .subtitleCell()
      let isRun = row == .setupRun
      content.text =
        isRun
        ? String(localized: "components.newWorkspaceSetupScriptField.runSetup", defaultValue: "Run setup")
        : String(localized: "components.newWorkspaceSetupScriptField.skip", defaultValue: "Skip")
      content.secondaryText = isRun ? setup?.command : nil
      content.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
      content.secondaryTextProperties.color = Palette.textSecondary
      cell.accessoryType = setupChoice == (isRun ? "run" : "skip") ? .checkmark : .none
      cell.tintColor = Palette.textPrimary
      cell.contentConfiguration = content
      return cell
    case .reuseBranch, .setupWait:
      content = .subtitleCell()
      let toggle = UISwitch()
      if row == .reuseBranch {
        content.text = String(localized: "workspace.branchChoice.existing", defaultValue: "Existing branch")
        content.secondaryText = reusableBranch?.localBranchName
        content.secondaryTextProperties.color = Palette.textSecondary
        toggle.isOn = reuseBranch
      } else {
        content.text = String(
          localized: "components.newWorkspaceSetupScriptField.startAgentAfterSetup", defaultValue: "Start agent after setup")
        toggle.isOn = agentWaits ?? repo?.agentWaitsForSetup ?? false
      }
      toggle.accessibilityLabel = content.text
      toggle.addAction(
        UIAction { [weak self, weak toggle] _ in
          guard let self, let toggle else { return }
          if row == .reuseBranch {
            self.reuseBranch = toggle.isOn
            if toggle.isOn { self.branchName = "" }
            self.errorText = nil
            self.refresh()
          } else {
            self.agentWaits = toggle.isOn
          }
        }, for: .valueChanged)
      cell.accessoryType = .none
      cell.accessoryView = toggle
      cell.selectionStyle = .none
      cell.contentConfiguration = content
      return cell
    case .setupToggle:
      content = .subtitleCell()
      content.text = String(localized: "components.newWorkspaceSetupScriptField.runSetup", defaultValue: "Run setup")
      content.secondaryText = setup?.command
      content.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
      content.secondaryTextProperties.color = Palette.textSecondary
      let toggle = UISwitch()
      toggle.isOn = runSetup
      toggle.accessibilityLabel = content.text
      toggle.addAction(
        UIAction { [weak self, weak toggle] _ in
          self?.runSetup = toggle?.isOn ?? true
          self?.refresh()
        }, for: .valueChanged)
      cell.accessoryType = .none
      cell.accessoryView = toggle
      cell.selectionStyle = .none
      cell.contentConfiguration = content
      return cell
    default:
      if sshGated {
        content.text = String(
          localized: "components.newWorktreeFormSheet.connectTargetFirst", defaultValue: "Connect target first")
      } else if agentCheck == .pending {
        content.text = String(
          localized: "components.newWorktreeModal.agentDetectionPending", defaultValue: "Checking installed agents…")
      } else {
        content.text = agent.title
        content.image = agent.image
      }
      if !sshGated, agentCheck == .failed {
        content = .subtitleCell()
        content.imageProperties.reservedLayoutSize = CGSize(width: 22, height: 22)
        content.image = agent.image
        content.text = agent.title
        content.secondaryText = String(
          localized: "components.newWorktreeModal.agentDetectionFailed", defaultValue: "Couldn’t check installed agents")
        content.secondaryTextProperties.color = Palette.textSecondary
        var configuration = UIButton.Configuration.glass()
        configuration.title = String(localized: "common.retry", defaultValue: "Retry")
        configuration.buttonSize = .small
        let retry = UIButton(
          configuration: configuration,
          primaryAction: UIAction { [weak self] _ in
            self?.agentsFor = nil
            self?.loadAgents()
          })
        retry.sizeToFit()
        cell.accessoryView = retry
      }
      enabled = !sshGated && (group != nil || agentCheck != .pending)
      cell.accessibilityLabel =
        "\(String(localized: "components.newWorktreeFormSheet.agent", defaultValue: "Agent")), \(content.text ?? "")"
    }
    content.textProperties.color = enabled ? Palette.textPrimary : Palette.textMuted
    cell.selectionStyle = .default
    cell.contentConfiguration = content
    cell.isUserInteractionEnabled = enabled
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    switch sections[indexPath.section].rows[indexPath.row] {
    case .addProject(let choice): openAddProject(choice)
    case .project: openProjects()
    case .runOn: openRunTargets()
    case .repos: openMembers()
    case .agent: openAgents()
    case .start: if start == .name { openSource() }
    case .setupRun, .setupSkip:
      Haptics.select()
      setupChoice = sections[indexPath.section].rows[indexPath.row] == .setupRun ? "run" : "skip"
      errorText = nil
      refresh()
    default: break
    }
  }
}

extension UISheetPresentationController.Detent.Identifier {
  static let form = Self("form")
}

extension UIColor {
  /// `#rrggbb`, as a project's badge colour is stored.
  convenience init?(cssHex: String) {
    var text = cssHex.trimmingCharacters(in: .whitespaces)
    if text.hasPrefix("#") { text.removeFirst() }
    guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
    self.init(hex: value)
  }
}

/// Where a new workspace starts: a name alone, or a source picked in Start from.
enum WorkspaceStart: Equatable {
  case name
  case workItem(GitHubWorkItem)
  /// A GitLab issue, or a merge request (`.pr`).
  case gitlab(GitHubWorkItem)
  case linear(TrackerIssue)
  case jira(TrackerIssue)
  case branch(BranchRef)
  /// A branch made under the typed name.
  case newBranch(String)

  var title: String {
    switch self {
    case .name: ""
    case .workItem(let item), .gitlab(let item): item.title
    case .linear(let issue), .jira(let issue): "\(issue.identifier) \(issue.title)"
    case .branch(let ref): ref.label
    case .newBranch(let name): name
    }
  }

  /// The folder and branch name this source suggests.
  var seededName: String? {
    switch self {
    case .workItem(let item):
      WorkspaceSourceName.hosted(title: item.title, number: item.number, kind: item.kind.rawValue).seed
    case .gitlab(let item):
      WorkspaceSourceName.hosted(title: item.title, number: item.number, kind: item.kind == .pr ? "mr" : "issue").seed
    case .linear(let issue), .jira(let issue):
      WorkspaceSourceName.identified(identifier: issue.identifier, title: issue.title).seed
    default: nil
    }
  }

  var url: URL? {
    switch self {
    case .workItem(let item), .gitlab(let item): URL(string: item.url)
    case .linear(let issue), .jira(let issue): URL(string: issue.url)
    default: nil
    }
  }

  var icon: Lucide {
    switch self {
    case .workItem(let item): item.kind == .pr ? .gitPullRequest : .circleDot
    case .gitlab(let item): item.kind == .pr ? .gitMerge : .circleDot
    case .linear: .listTodo
    case .jira: .listChecks
    default: .gitBranch
    }
  }

  /// A title made branch-safe the way the desktop seeds names from one (slugifyForWorkspaceName).
  static func slug(_ input: String) -> String { WorkspaceSourceName.slug(input) }
}

/// A form section's label (components/list/ListGroup.tsx SectionHeader): 13 pt secondary text, with a muted note at
/// the trailing edge, or a chevron when the section folds.
final class FormSectionHeader: UITableViewHeaderFooterView {
  private let title = UILabel()
  private let trailing = UILabel()
  private let chevron = UIImageView()
  private var onToggle: (() -> Void)?

  override init(reuseIdentifier: String?) {
    super.init(reuseIdentifier: reuseIdentifier)
    title.font = .systemFont(ofSize: 13, weight: .medium)
    title.textColor = Palette.textSecondary
    trailing.font = .systemFont(ofSize: 13, weight: .medium)
    trailing.textColor = Palette.textSecondary
    chevron.tintColor = Palette.textSecondary
    chevron.contentMode = .center
    let stack = UIStackView(arrangedSubviews: [title, UIView(), trailing, chevron])
    stack.alignment = .center
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Spacing.lg),
      stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
      stack.heightAnchor.constraint(greaterThanOrEqualToConstant: 18),
    ])
    addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggle)))
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ text: String, trailing note: String? = nil, expanded: Bool? = nil, onToggle: (() -> Void)? = nil) {
    title.text = text
    trailing.text = note
    trailing.isHidden = note == nil
    chevron.isHidden = expanded == nil
    chevron.image = (expanded == true ? Lucide.chevronUp : Lucide.chevronDown).image(size: 14)
    self.onToggle = onToggle
    accessibilityTraits = onToggle == nil ? .header : [.header, .button]
  }

  @objc private func toggle() { onToggle?() }
}

/// A bordered text box (components/composer-input/TextField.tsx): no fill, an `inputBorder` edge, 44 pt tall.
private final class BorderedBox: UIView {
  override init(frame: CGRect) {
    super.init(frame: frame)
    layer.cornerRadius = Radius.control
    layer.cornerCurve = .continuous
    layer.borderWidth = 1
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (box: BorderedBox, _) in box.updateBorder() }
    updateBorder()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func updateBorder() {
    layer.borderColor = Palette.inputBorder.resolvedColor(with: traitCollection).cgColor
  }
}

/// Start from: a bordered field that opens the source picker, or the picked source with a button to clear it.
private final class StartFieldCell: UITableViewCell {
  private let box = BorderedBox()
  private let placeholder = UILabel()
  private let selection = UIStackView()
  private let icon = UIImageView()
  private let title = UILabel()
  private let open = UIButton(type: .system)
  private let clear = UIButton(type: .system)
  private var url: URL?
  private var onClear: (() -> Void)?

  override func layoutSubviews() {
    super.layoutSubviews()
    // The grouped list rounds and clips every cell to its section's large corners, which would cut the
    // bordered field's own corners off; the bare field keeps its corners.
    if !box.isHidden { unclip() }
  }

  func unclip() {
    for layer in [layer, contentView.layer] {
      layer.cornerRadius = 0
      layer.mask = nil
      layer.masksToBounds = false
    }
  }

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    box.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(box)
    placeholder.font = .systemFont(ofSize: 16)
    placeholder.translatesAutoresizingMaskIntoConstraints = false
    box.addSubview(placeholder)

    icon.tintColor = Palette.textSecondary
    icon.contentMode = .center
    title.font = .systemFont(ofSize: 17)
    title.textColor = Palette.textPrimary
    clear.setImage(Lucide.x.image(size: 17), for: .normal)
    clear.tintColor = Palette.textSecondary
    clear.accessibilityLabel = String(
      localized: "components.smartWorkspaceSourceField.clearSelectedSource", defaultValue: "Clear selected source")
    clear.addAction(UIAction { [weak self] _ in self?.onClear?() }, for: .primaryActionTriggered)
    open.setImage(Lucide.externalLink.image(size: 17), for: .normal)
    open.tintColor = Palette.textSecondary
    open.accessibilityLabel = String(
      localized: "components.smartWorkspaceSourceField.openSelectedSource", defaultValue: "Open selected source")
    open.addAction(
      UIAction { [weak self] _ in if let url = self?.url { UIApplication.shared.open(url) } }, for: .primaryActionTriggered)
    selection.addArrangedSubview(icon)
    selection.addArrangedSubview(title)
    selection.addArrangedSubview(open)
    selection.addArrangedSubview(clear)
    selection.spacing = Spacing.md
    selection.alignment = .center
    selection.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(selection)
    NSLayoutConstraint.activate([
      box.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      box.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      box.topAnchor.constraint(equalTo: contentView.topAnchor),
      box.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      box.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
      placeholder.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: Spacing.md + 4),
      placeholder.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -Spacing.md),
      placeholder.centerYAnchor.constraint(equalTo: box.centerYAnchor),
      selection.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
      selection.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor, constant: Spacing.sm),
      selection.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: 22),
      open.widthAnchor.constraint(equalToConstant: 36),
      open.heightAnchor.constraint(equalToConstant: 36),
      clear.widthAnchor.constraint(equalToConstant: 36),
      clear.heightAnchor.constraint(equalToConstant: 36),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ start: WorkspaceStart, name: String, enabled: Bool, onClear: @escaping () -> Void) {
    self.onClear = onClear
    let picked = start != .name
    box.isHidden = picked
    selection.isHidden = !picked
    // The field has no group behind it, only its border; a picked source sits in a row like the others.
    backgroundConfiguration = picked ? .listGroupedCell() : .clear()
    selectionStyle = picked ? .none : .default
    placeholder.text =
      name.isEmpty
      ? String(
        localized: "components.smartWorkspaceSourceField.searchPlaceholder", defaultValue: "Type a name or search a source")
      : name
    placeholder.textColor = name.isEmpty ? Palette.textMuted : Palette.textPrimary
    box.alpha = enabled ? 1 : Feedback.disabledOpacity
    url = start.url
    open.isHidden = url == nil
    icon.image = start.icon.image(size: 18)
    title.text = start.title
    accessibilityLabel =
      picked ? start.title : String(localized: "components.newWorktreeFormSheet.startFrom", defaultValue: "Start from")
    accessibilityValue = picked ? nil : name
    accessibilityTraits = picked ? .staticText : .button
  }
}

/// An option's own label above its bordered field (forms/NewWorktreeFormOptions.tsx).
private final class LabeledFieldCell: UITableViewCell, UITextFieldDelegate {
  private let label = UILabel()
  private let box = BorderedBox()
  private let field = UITextField()
  private var onChange: ((String) -> Void)?

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    backgroundConfiguration = .clear()
    selectionStyle = .none
    label.font = .systemFont(ofSize: 13)
    label.textColor = Palette.textSecondary
    label.translatesAutoresizingMaskIntoConstraints = false
    field.font = .systemFont(ofSize: 16)
    field.textColor = Palette.textPrimary
    field.autocapitalizationType = .none
    field.autocorrectionType = .no
    field.returnKeyType = .done
    field.clearButtonMode = .whileEditing
    field.delegate = self
    field.translatesAutoresizingMaskIntoConstraints = false
    field.addAction(UIAction { [weak self] _ in self?.onChange?(self?.field.text ?? "") }, for: .editingChanged)
    box.translatesAutoresizingMaskIntoConstraints = false
    box.addSubview(field)
    contentView.addSubview(label)
    contentView.addSubview(box)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Spacing.md),
      label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      label.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Spacing.xs),
      box.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 6),
      box.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      box.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      box.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -Spacing.sm),
      box.heightAnchor.constraint(equalToConstant: 44),
      field.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: Spacing.md),
      field.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -Spacing.sm),
      field.topAnchor.constraint(equalTo: box.topAnchor),
      field.bottomAnchor.constraint(equalTo: box.bottomAnchor),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(label text: String, placeholder: String, text value: String, onChange: @escaping (String) -> Void) {
    label.text = text
    field.placeholder = placeholder
    field.text = value
    field.accessibilityLabel = text
    self.onChange = onChange
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    textField.resignFirstResponder()
    return true
  }
}


/// A picker drawer's list (components/sheets/PickerListDrawer.tsx): a title, the choices, a check on the current one.
/// Picking one returns to the form.
final class ChoiceListViewController: UITableViewController {
  struct Choice {
    var title: String
    var subtitle: String? = nil
    var image: UIImage? = nil
    var selected: Bool
  }

  private let choices: [Choice]
  /// A last row that isn't one of the choices, such as Add project….
  private let action: (title: String, run: () -> Void)?
  private let onPick: (Int) -> Void

  init(title: String, choices: [Choice], action: (title: String, run: () -> Void)? = nil, onPick: @escaping (Int) -> Void) {
    self.choices = choices
    self.action = action
    self.onPick = onPick
    super.init(style: .insetGrouped)
    self.title = title
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "choice")
  }

  override func numberOfSections(in tableView: UITableView) -> Int { action == nil ? 1 : 2 }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { section == 0 ? choices.count : 1 }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    if indexPath.section == 1 {
      let cell = tableView.dequeueReusableCell(withIdentifier: "choice", for: indexPath)
      var content = UIListContentConfiguration.cell()
      content.text = action?.title
      content.image = Lucide.plus.image(size: 18)
      content.imageProperties.tintColor = Palette.textSecondary
      content.imageProperties.reservedLayoutSize = CGSize(width: 22, height: 22)
      cell.contentConfiguration = content
      cell.accessoryType = .none
      return cell
    }
    let choice = choices[indexPath.row]
    let cell = tableView.dequeueReusableCell(withIdentifier: "choice", for: indexPath)
    var content = UIListContentConfiguration.subtitleCell()
    content.text = choice.title
    content.secondaryText = choice.subtitle
    content.secondaryTextProperties.color = Palette.textSecondary
    content.image = choice.image
    content.imageProperties.reservedLayoutSize = CGSize(width: 22, height: 22)
    cell.contentConfiguration = content
    cell.accessoryType = choice.selected ? .checkmark : .none
    cell.tintColor = Palette.textPrimary
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    if indexPath.section == 1 {
      tableView.deselectRow(at: indexPath, animated: true)
      action?.run()
      return
    }
    Haptics.select()
    onPick(indexPath.row)
    navigationController?.popViewController(animated: true)
  }
}
