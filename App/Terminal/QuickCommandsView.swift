import OrcaCore
import SwiftUI
import UIKit

/// Runs a saved command: at the prompt of a terminal, or in a tab of its own.
@MainActor
struct QuickCommandLauncher {
  enum Place { case newTab, here }

  let session: HostSession
  let worktreeId: String
  /// The terminal a command can run in where it stands.
  weak var terminal: TerminalTabController?
  /// An agent prompt opened a chat or a terminal.
  var onLaunched: (AgentLaunchResult) -> Void

  var canRunHere: Bool { terminal?.model?.phase == .live }

  /// False when nothing was started, and the list stays open.
  func run(_ command: QuickCommand, in place: Place) -> Bool {
    guard session.connectionState == .connected else {
      Toast.shared.show(
        String(localized: "session.quickCommandLaunch.runFailed", defaultValue: "Couldn't run \(Self.name(command))"), kind: .error)
      return false
    }
    guard command.isRunnable else {
      Toast.shared.show(String(
        localized: "session.quickCommandLaunch.editBeforeRunning", defaultValue: "Edit this quick command before running it"), kind: .error)
      return false
    }
    if place == .here, case .shell(let text, let appendEnter) = command.action, let model = terminal?.model {
      model.send(QuickCommand.flattened(text) + (appendEnter ? "\r" : ""))
      if !appendEnter { inserted(command) }
      return true
    }
    let api = session.api
    let selector = "id:\(worktreeId)"
    Task {
      do {
        switch command.action {
        case .shell(let text, true):
          try await api.createTerminalTab(worktree: selector, running: QuickCommand.flattened(text))
        case .shell(let text, false):
          guard let handle = try await api.createTerminalTab(worktree: selector),
            try await api.typeIntoTerminal(QuickCommand.flattened(text), handle: handle)
          else { return fail(command) }
          inserted(command)
        case .agent(let agent, let prompt):
          let result = try await api.launchAgent(agent, worktree: selector, prompt: prompt, source: "quick_command")
          onLaunched(result)
          if let notice = result.notice { Toast.shared.show(notice) }
        }
      } catch {
        fail(command)
      }
    }
    return true
  }

  private func inserted(_ command: QuickCommand) {
    Toast.shared.show(String(localized: "session.quickCommandLaunch.inserted", defaultValue: "\(Self.name(command)) inserted"))
  }

  private func fail(_ command: QuickCommand) {
    Toast.shared.show(
      String(localized: "session.quickCommandLaunch.runFailed", defaultValue: "Couldn't run \(Self.name(command))"), kind: .error)
  }

  private static func name(_ command: QuickCommand) -> String {
    command.label.isEmpty ? String(localized: "session.quickCommandLaunch.defaultLabel", defaultValue: "Quick command") : command.label
  }
}

/// The saved commands of a computer (QuickCommandsSheet.tsx). Present `sheet(...)`; it closes itself after a run.
@MainActor
enum QuickCommands {
  /// Whether a workspace takes them at all; the menus leave the entry out otherwise.
  static func areOffered(session: HostSession, worktreeId: String) -> Bool {
    guard let worktree = session.worktree(id: worktreeId) else { return false }
    return !worktree.isFolderWorkspace
  }

  /// Nil after saying why, when the computer cannot keep commands or has not said yet.
  static func sheet(launcher: QuickCommandLauncher, runsHere: Bool) -> UIViewController? {
    guard let status = launcher.session.status else {
      Toast.shared.show(String(
        localized: "session.tabStrip.checkingCapabilities", defaultValue: "Checking desktop capabilities — try again in a moment"))
      return nil
    }
    guard status.supports(HostCapability.quickCommands) else {
      Toast.shared.show(String(
        localized: "session.tabStrip.quickCommandsUpdateRequired", defaultValue: "Desktop update required for quick commands"))
      return nil
    }
    let repo = launcher.session.worktree(id: launcher.worktreeId).flatMap { launcher.session.repo(id: $0.repoId) }
    let host = UIHostingController(rootView: QuickCommandsView(
      model: QuickCommandsModel(api: launcher.session.api), launcher: launcher, runsHere: runsHere && launcher.canRunHere, repo: repo,
      capabilities: status.capabilities))
    host.sheetPresentationController?.detents = [.medium(), .large()]
    host.sheetPresentationController?.prefersGrabberVisible = true
    return host
  }
}

@MainActor @Observable
final class QuickCommandsModel {
  @ObservationIgnored let store: QuickCommandStore
  private(set) var list: QuickCommandList?
  private(set) var isLoading = false
  private(set) var error: String?

  init(api: HostAPI) {
    store = QuickCommandStore(api: api)
    store.onChange = { [weak self] in self?.adopt() }
  }

  private func adopt() {
    list = store.list
    isLoading = store.isLoading
    error =
      switch store.failure {
      case nil: nil
      case .load(let message):
        message ?? String(localized: "session.useQuickCommands.loadFailed", defaultValue: "Failed to load quick commands")
      case .save(let message):
        message ?? String(localized: "session.useQuickCommands.saveFailed", defaultValue: "Failed to save quick command")
      }
  }
}

private struct QuickCommandsView: View {
  @State var model: QuickCommandsModel
  let launcher: QuickCommandLauncher
  /// Whether a tap runs in the terminal on screen; otherwise it opens a new tab.
  let runsHere: Bool
  let repo: Repo?
  let capabilities: Set<String>

  @State private var query = ""
  @State private var editing: Editing?
  @State private var deleting: QuickCommand?
  @Environment(\.dismiss) private var dismiss

  private struct Editing: Identifiable {
    let id = UUID()
    var command: QuickCommand?
  }

  private var count: Int { model.list?.visibleCount(repoId: repo?.id) ?? 0 }

  var body: some View {
    NavigationStack {
      let found = model.list?.search(query, repoId: repo?.id) ?? (project: [], global: [])
      List {
        if let error = model.error {
          Text(error).foregroundStyle(Color(uiColor: Palette.statusRed))
        }
        if model.isLoading, model.list == nil {
          ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
        } else if model.list != nil, count == 0 {
          note(String(localized: "session.quickCommandsList.emptyState", defaultValue: "No quick commands yet."))
        } else if model.list != nil, found.project.isEmpty, found.global.isEmpty {
          note(String(localized: "session.quickCommandsList.noMatches", defaultValue: "No matching quick commands."))
        }
        group(String(localized: "session.quickCommandsList.projectGroup", defaultValue: "This project"), found.project)
        group(String(localized: "session.quickCommandsList.globalGroup", defaultValue: "Global"), found.global)
        Section {
          Button {
            editing = Editing()
          } label: {
            Label {
              Text(String(localized: "session.quickCommandsList.newCommand", defaultValue: "New quick command"))
            } icon: {
              Image(uiImage: Lucide.plus.image(size: 18))
            }
          }
          .disabled(model.list == nil)
        }
      }
      .modifier(SearchWhenUseful(query: $query, shows: count > 1 || !query.isEmpty))
      .refreshable { await model.store.load() }
      .navigationTitle(String(localized: "session.quickCommandsSheet.title", defaultValue: "Quick Commands"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(role: .close) { dismiss() }
        }
      }
      .alert(
        String(localized: "common.delete", defaultValue: "Delete"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
        presenting: deleting
      ) { command in
        Button(String(localized: "common.delete", defaultValue: "Delete"), role: .destructive) {
          Task { await model.store.delete(command.id) }
        }
        Button(String(localized: "common.cancel", defaultValue: "Cancel"), role: .cancel) {}
      } message: { command in
        Text(
          (command.label.isEmpty ? String(localized: "session.quickCommandsSheet.untitled", defaultValue: "Untitled") : command.label) + "\n"
            + String(
              localized: "session.quickCommandsSheet.deleteConfirmMessage",
              defaultValue: "This quick command will be removed from your saved list."))
      }
    }
    .sheet(item: $editing) { editing in
      QuickCommandEditor(model: model, command: editing.command, repo: repo, capabilities: capabilities)
    }
    .task { await model.store.load() }
  }

  private func note(_ text: String) -> some View {
    Text(text).foregroundStyle(.secondary).frame(maxWidth: .infinity).multilineTextAlignment(.center).listRowBackground(Color.clear)
  }

  @ViewBuilder
  private func group(_ title: String, _ commands: [QuickCommand]) -> some View {
    if !commands.isEmpty {
      Section(title) {
        ForEach(commands) { command in row(command) }
      }
    }
  }

  private func row(_ command: QuickCommand) -> some View {
    HStack(spacing: Spacing.md) {
      Button {
        launch(command, in: runsHere ? .here : .newTab)
      } label: {
        HStack(spacing: Spacing.md) {
          icon(command)
          VStack(alignment: .leading, spacing: 2) {
            Text(command.label.isEmpty
              ? String(localized: "session.quickCommandsSheet.untitled", defaultValue: "Untitled") : command.label)
              .foregroundStyle(Color(uiColor: Palette.textPrimary))
              .lineLimit(1)
            preview(command)
          }
          Spacer(minLength: 0)
        }
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(String(localized: "session.quickCommandRow.runCommand", defaultValue: "Run \(command.label)"))
      Menu {
        actions(command)
      } label: {
        Image(uiImage: Lucide.ellipsis.image(size: 18)).foregroundStyle(.secondary).frame(width: 36, height: 36).contentShape(.rect)
      }
      .accessibilityLabel(String(localized: "session.queuedMessageCardRow.moreActions", defaultValue: "More actions"))
    }
    .contextMenu { actions(command) }
    .swipeActions {
      Button(role: .destructive) { deleting = command } label: {
        Text(String(localized: "common.delete", defaultValue: "Delete"))
      }
      .tint(Color(uiColor: Palette.statusRed))
      Button(String(localized: "common.edit", defaultValue: "Edit")) { editing = Editing(command: command) }
    }
  }

  @ViewBuilder
  private func icon(_ command: QuickCommand) -> some View {
    let image: UIImage =
      if case .agent(let id, _) = command.action, let mark = AgentMark.icon(for: id) { mark.image(size: 18) } else { Lucide.play.image(size: 18) }
    Image(uiImage: image).foregroundStyle(.secondary).frame(width: 24)
  }

  @ViewBuilder
  private func preview(_ command: QuickCommand) -> some View {
    let text = String(command.body.prefix(240)).split(whereSeparator: \.isNewline).joined(separator: " ")
    if case .agent(let id, _) = command.action {
      Text(verbatim: "\(NewWorkspaceViewController.agentNames[id] ?? id): \(text)")
        .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
    } else {
      Text(verbatim: text).font(.footnote.monospaced()).foregroundStyle(.secondary).lineLimit(1)
    }
  }

  @ViewBuilder
  private func actions(_ command: QuickCommand) -> some View {
    if launcher.canRunHere, case .shell = command.action {
      let other = runsHere ? QuickCommandLauncher.Place.newTab : .here
      Button {
        launch(command, in: other)
      } label: {
        Label {
          Text(other == .here
            ? String(localized: "orcaios.quickCommands.runHere", defaultValue: "Run in this terminal")
            : String(localized: "orcaios.quickCommands.runInNewTab", defaultValue: "Run in a new tab"))
        } icon: {
          Image(uiImage: (other == .here ? Lucide.squareTerminal : Lucide.plus).image(size: 18))
        }
      }
    }
    Button { copy(command) } label: {
      Label { Text(String(localized: "common.copy", defaultValue: "Copy")) } icon: { Image(uiImage: Lucide.copy.image(size: 18)) }
    }
    Button { editing = Editing(command: command) } label: {
      Label { Text(String(localized: "common.edit", defaultValue: "Edit")) } icon: { Image(uiImage: Lucide.pencil.image(size: 18)) }
    }
    Button(role: .destructive) { deleting = command } label: {
      Label { Text(String(localized: "common.delete", defaultValue: "Delete")) } icon: { Image(uiImage: Lucide.trash2.image(size: 18)) }
    }
  }

  private func launch(_ command: QuickCommand, in place: QuickCommandLauncher.Place) {
    if launcher.run(command, in: place) { dismiss() }
  }

  private func copy(_ command: QuickCommand) {
    guard command.body.contains(where: { !$0.isWhitespace }) else {
      Toast.shared.show(String(localized: "session.quickCommandRow.nothingToCopy", defaultValue: "Nothing to copy"))
      return
    }
    UIPasteboard.general.string = command.body
    Toast.shared.show(String(localized: "common.copied", defaultValue: "Copied"))
  }
}

private struct SearchWhenUseful: ViewModifier {
  @Binding var query: String
  let shows: Bool

  func body(content: Content) -> some View {
    if shows {
      content.searchable(
        text: $query, placement: .navigationBarDrawer(displayMode: .always),
        prompt: String(localized: "session.quickCommandsList.searchPlaceholder", defaultValue: "Search quick commands..."))
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
    } else {
      content
    }
  }
}

private struct QuickCommandEditor: View {
  let model: QuickCommandsModel
  let repo: Repo?
  let capabilities: Set<String>
  /// A save that failed may still have arrived, so every try keeps the same id.
  @State private var id: QuickCommand.ID?
  private let isNew: Bool

  @State private var label: String
  @State private var isAgent: Bool
  @State private var command: String
  @State private var appendEnter: Bool
  @State private var agent: String?
  @State private var prompt: String
  @State private var scope: String?
  @State private var advanced: Bool
  @State private var saving = false
  @State private var error: String?
  @Environment(\.dismiss) private var dismiss

  init(model: QuickCommandsModel, command: QuickCommand?, repo: Repo?, capabilities: Set<String>) {
    self.model = model
    self.repo = repo
    self.capabilities = capabilities
    isNew = command == nil
    _id = State(initialValue: command?.id)
    _label = State(initialValue: command?.label ?? "")
    let scope = command == nil ? repo?.id : command?.repoId
    _scope = State(initialValue: scope)
    _advanced = State(initialValue: scope != nil)
    switch command?.action {
    case .agent(let agent, let prompt):
      _isAgent = State(initialValue: true)
      _agent = State(initialValue: agent)
      _prompt = State(initialValue: prompt)
      _command = State(initialValue: "")
      _appendEnter = State(initialValue: true)
    case .shell(let text, let enter):
      _isAgent = State(initialValue: false)
      _agent = State(initialValue: nil)
      _prompt = State(initialValue: "")
      _command = State(initialValue: text)
      _appendEnter = State(initialValue: enter)
    case nil:
      _isAgent = State(initialValue: false)
      _agent = State(initialValue: nil)
      _prompt = State(initialValue: "")
      _command = State(initialValue: "")
      _appendEnter = State(initialValue: true)
    }
  }

  private var draft: QuickCommand? {
    if isAgent {
      guard let agent, !QuickCommand.promptSize(prompt, capabilities: capabilities).isTooLong else { return nil }
      let made = QuickCommand(id: id, label: label, action: .agent(id: agent, prompt: prompt), repoId: scope)
      return made.isRunnable && !made.label.isEmpty ? made : nil
    }
    let made = QuickCommand(id: id, label: label, action: .shell(command: command, appendEnter: appendEnter), repoId: scope)
    return made.isRunnable && !made.label.isEmpty ? made : nil
  }

  var body: some View {
    NavigationStack {
      Form {
        if let error {
          Text(error).foregroundStyle(Color(uiColor: Palette.statusRed))
        }
        Section(String(localized: "session.quickCommandEditorForm.label", defaultValue: "Label")) {
          TextField(String(localized: "session.quickCommandEditorForm.labelPlaceholder", defaultValue: "Start dev server"), text: $label)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onChange(of: label) { _, next in
              if next.count > QuickCommand.labelLimit { label = String(next.prefix(QuickCommand.labelLimit)) }
            }
        }
        Section(String(localized: "session.quickCommandEditorForm.action", defaultValue: "Action")) {
          Picker(String(localized: "session.quickCommandEditorForm.action", defaultValue: "Action"), selection: $isAgent) {
            Text(String(localized: "session.quickCommandEditorForm.terminalCommand", defaultValue: "Terminal Command")).tag(false)
            Text(String(localized: "session.quickCommandEditorForm.agentPrompt", defaultValue: "Agent Prompt")).tag(true)
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          if isAgent {
            NavigationLink {
              AgentPicker(selected: $agent)
            } label: {
              LabeledContent(
                String(localized: "session.quickCommandEditorForm.agent", defaultValue: "Agent"),
                value: agent.map { NewWorkspaceViewController.agentNames[$0] ?? $0 }
                  ?? String(localized: "session.quickCommandEditorForm.chooseAgent", defaultValue: "Choose agent"))
            }
          }
        }
        body(of: isAgent)
        Section {
          DisclosureGroup(String(localized: "session.quickCommandEditorForm.advanced", defaultValue: "Advanced"), isExpanded: $advanced) {
            if !isAgent {
              Toggle(isOn: $appendEnter) {
                Text(String(localized: "session.quickCommandEditorForm.appendEnter", defaultValue: "Append Enter"))
                Text(String(
                  localized: "session.quickCommandEditorForm.appendEnterDescription",
                  defaultValue: "Submit immediately instead of only inserting text."))
              }
            }
            Picker(String(localized: "session.quickCommandEditorForm.scope", defaultValue: "Scope"), selection: $scope) {
              Text(String(localized: "session.quickCommandEditorForm.globalScope", defaultValue: "Global")).tag(String?.none)
              // A command of a sibling checkout keeps its own project.
              if let project = scope ?? repo?.id {
                Text(repo?.displayName ?? String(localized: "session.quickCommandEditorForm.projectScope", defaultValue: "Project"))
                  .tag(String?.some(project))
              }
            }
          }
        }
      }
      .navigationTitle(isNew
        ? String(localized: "session.quickCommandsSheet.addTitle", defaultValue: "Add Quick Command")
        : String(localized: "session.quickCommandsSheet.editTitle", defaultValue: "Edit Quick Command"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(String(localized: "common.cancel", defaultValue: "Cancel")) { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          if saving {
            ProgressView()
          } else {
            Button(isNew
              ? String(localized: "session.quickCommandsSheet.add", defaultValue: "Add")
              : String(localized: "common.save", defaultValue: "Save")
            ) { save() }
            .disabled(draft == nil || model.list == nil)
          }
        }
      }
    }
  }

  @ViewBuilder
  private func body(of isAgent: Bool) -> some View {
    if isAgent {
      let size = QuickCommand.promptSize(prompt, capabilities: capabilities)
      Section {
        TextField(
          String(
            localized: "session.quickCommandEditorForm.promptPlaceholder", defaultValue: "Ask the agent to investigate this workspace"),
          text: $prompt, axis: .vertical
        )
        .lineLimit(4...12)
      } header: {
        Text(String(localized: "session.quickCommandEditorForm.prompt", defaultValue: "Prompt"))
      } footer: {
        if size.isTooLong {
          VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(size.isOlderHostLimit
              ? String(
                localized: "session.quickCommandEditorForm.longerPromptsNeedNewerOrca",
                defaultValue: "Too long for this computer. Longer prompts need a newer version.")
              : String(localized: "session.quickCommandEditorForm.promptTooLong", defaultValue: "Too long to save."))
              .foregroundStyle(Color(uiColor: Palette.statusRed))
            Text(Self.meter(size))
          }
        } else {
          Text(String(
            localized: "session.quickCommandEditorForm.promptHint", defaultValue: "Supports skills, file paths, and built-in commands."))
        }
      }
    } else {
      Section(String(localized: "session.quickCommandEditorForm.commandText", defaultValue: "Command Text")) {
        TextField(text: $command, axis: .vertical) { Text(verbatim: "npm run dev") }
          .font(.body.monospaced())
          .lineLimit(3...10)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .onChange(of: command) { _, next in
            if next.count > QuickCommand.commandLimit { command = String(next.prefix(QuickCommand.commandLimit)) }
          }
      }
    }
  }

  private static func meter(_ size: QuickCommand.PromptSize) -> String {
    if size.isOlderHostLimit {
      let used = size.used.formatted()
      let max = size.max.formatted()
      return String(localized: "session.quickCommandEditorForm.promptSizeCharacters", defaultValue: "\(used) / \(max) characters")
    }
    let used = ((size.used + 1023) / 1024).formatted()
    let max = ((size.max + 1023) / 1024).formatted()
    return String(localized: "session.quickCommandEditorForm.promptSizeKilobytes", defaultValue: "\(used) KB / \(max) KB")
  }

  private func save() {
    guard !saving, let draft else { return }
    id = draft.id
    saving = true
    error = nil
    Task {
      let saved = await model.store.save(draft)
      saving = false
      if saved {
        dismiss()
      } else {
        error = model.error ?? String(localized: "session.useQuickCommands.saveFailed", defaultValue: "Failed to save quick command")
      }
    }
  }
}

private struct AgentPicker: View {
  @Binding var selected: String?
  @Environment(\.dismiss) private var dismiss

  private static let agents = QuickCommand.promptAgents
    .map { (id: $0, name: NewWorkspaceViewController.agentNames[$0] ?? $0) }
    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

  var body: some View {
    List(Self.agents, id: \.id) { agent in
      Button {
        selected = agent.id
        dismiss()
      } label: {
        HStack(spacing: Spacing.md) {
          Group {
            if let mark = AgentMark.icon(for: agent.id) { Image(uiImage: mark.image(size: 18)) }
          }
          .frame(width: 24)
          Text(agent.name)
          Spacer()
          if selected == agent.id { Image(uiImage: Lucide.check.image(size: 16)) }
        }
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(selected == agent.id ? .isSelected : [])
    }
    .navigationTitle(String(localized: "session.quickCommandsSheet.chooseAgentTitle", defaultValue: "Choose Agent"))
    .navigationBarTitleDisplayMode(.inline)
  }
}
