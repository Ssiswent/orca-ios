import OrcaCore
import UIKit

/// Pasting a server URL or start command is the whole job; the host reads it (tools/MobileBotAddToolPage.tsx).
final class BotAddToolViewController: SettingsActionPageController {
  private let route: BotRoute
  private let preset: (source: String, name: String)?
  private let onAdded: (BotTool) -> Void
  private let field = BotFieldCell(
    placeholder: String(localized: "bots.tools.sourcePlaceholder", defaultValue: "https://… or npx …"),
    label: String(localized: "bots.tools.sourceLabel", defaultValue: "Server URL or start command"), code: true)
  private var saving = false
  private var error: String?
  private var shownState: [AnyHashable] = []

  /// `preset` is an app's address, to change before Add, and its name on the bot.
  init(route: BotRoute, preset: (source: String, name: String)? = nil, onAdded: @escaping (BotTool) -> Void) {
    self.route = route
    self.preset = preset
    self.onAdded = onAdded
    super.init()
    field.text = preset?.source ?? ""
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// `onAdded` runs once the sheet has gone.
  static func sheet(route: BotRoute, preset: (source: String, name: String)? = nil, onAdded: @escaping (BotTool) -> Void) -> UIViewController {
    let navigation = UINavigationController(rootViewController: BotAddToolViewController(route: route, preset: preset, onAdded: onAdded))
    navigation.sheetPresentationController?.prefersGrabberVisible = true
    return navigation
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.tools.add", defaultValue: "Add a tool")
    navigationItem.subtitle = [route.bot.map { BotRowText.agentName($0.agent) }, route.session.name].compactMap { $0 }.joined(separator: " · ")
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      title: String(localized: "bots.tools.addButton", defaultValue: "Add"), style: .prominent, target: self, action: #selector(add as () -> Void))
    field.onChange = { [weak self] _ in
      self?.error = nil
      self?.update()
    }
    field.onReturn = { [weak self] in self?.add() }
    update()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    field.field.becomeFirstResponder()
  }

  override func updateProperties() {
    super.updateProperties()
    _ = route.online
    update()
  }

  private var name: String {
    ToolNaming.free(preset?.name ?? ToolNaming.name(from: field.trimmed), taken: route.tools.tools?.taken() ?? [])
  }

  private func update() {
    let typed = field.trimmed
    navigationItem.rightBarButtonItem?.isEnabled = !typed.isEmpty && route.online && !saving
    navigationItem.leftBarButtonItem?.isEnabled = !saving
    isModalInPresentation = saving
    field.field.isEnabled = !saving
    let url = ToolNaming.isURL(typed)
    let state: [AnyHashable] = [typed.isEmpty, url, typed.isEmpty ? "" : name, error, saving, route.online]
    guard sections.isEmpty || state != shownState else { return }
    shownState = state
    let focused = field.field.isFirstResponder
    var next = [
      Section(
        header: String(localized: "bots.tools.sourceLabel", defaultValue: "Server URL or start command"), footer: route.online ? nil : route.offlineText,
        rows: [.custom(field)])
    ]
    if let error { next.append(Section(rows: [.status(icon: .triangleAlert, color: Palette.statusRed, title: error, detail: nil)])) }
    if !typed.isEmpty {
      next.append(
        Section(
          header: String(localized: "bots.tools.details", defaultValue: "Details"),
          footer: url ? nil : String(localized: "bots.tools.trust", defaultValue: "Only add software you trust."),
          rows: [
            .value(
              title: String(localized: "bots.tools.serverType", defaultValue: "Server type"),
              value: url
                ? String(localized: "bots.tools.urlMode", defaultValue: "Connect to a URL")
                : String(localized: "bots.tools.commandMode", defaultValue: "Run a command")),
            .value(title: String(localized: "bots.tools.serverName", defaultValue: "Server name"), value: name),
          ]))
    }
    sections = next
    if focused, !saving { field.field.becomeFirstResponder() }
  }

  @objc private func add() {
    let typed = field.trimmed
    guard !typed.isEmpty, !saving, route.online else { return }
    saving = true
    error = nil
    let name = name
    update()
    Task {
      do {
        let tool = try await route.session.api.addBotTool(botId: route.botId, source: typed, name: name)
        // Read first, so the new tool's page opens straight from Add.
        await route.tools.reread(recheck: true)
        let done = onAdded
        dismiss(animated: true) { done(tool) }
      } catch {
        saving = false
        self.error = ToolText.error(error, session: route.session)
        update()
      }
    }
  }
}

/// A tool's saved form, one page per value; saved header and variable values never reach the phone, only their names
/// (tools/MobileBotEditToolPage.tsx).
final class BotEditToolViewController: BotSettingsPageController {
  private let name: String
  private let onSaved: (BotTool) -> Void
  private var saved: ToolDetails?
  private var onWindows = false
  private var draft: ToolDraft?
  private var readError: String?
  private var reading = false
  private var saving = false
  private var error: String?

  init(route: BotRoute, name: String, onSaved: @escaping (BotTool) -> Void) {
    self.name = name
    self.onSaved = onSaved
    super.init(route: route)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  static func sheet(route: BotRoute, name: String, onSaved: @escaping (BotTool) -> Void) -> UIViewController {
    let navigation = UINavigationController(rootViewController: BotEditToolViewController(route: route, name: name, onSaved: onSaved))
    navigation.isModalInPresentation = true
    return navigation
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "bots.tools.editTitle", defaultValue: "Edit tool")
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      title: String(localized: "bots.tools.save", defaultValue: "Save"), style: .prominent, target: self, action: #selector(saveDraft))
  }

  private func read() {
    guard saved == nil, !reading, route.online else { return }
    reading = true
    readError = nil
    Task {
      do {
        async let windows = session.api.botToolsRunOnWindows(botId: route.botId)
        let details = try await session.api.botToolDetails(botId: route.botId, name: name)
        onWindows = try await windows
        saved = details
        draft = ToolDraft(details)
      } catch {
        readError = ToolText.error(error, session: session)
      }
      refresh()
      reading = false
    }
  }

  private var problem: ToolDraft.Problem? {
    guard let draft, let saved else { return nil }
    return draft.problem(onWindows: onWindows, saved: saved)
  }

  override func build(_ bot: Bot) -> [Section] {
    navigationItem.subtitle = "\(BotRowText.agentName(bot.agent)) · \(session.name)"
    navigationItem.leftBarButtonItem?.isEnabled = !saving
    navigationItem.rightBarButtonItem?.isEnabled = draft != nil && problem == nil && !saving && route.online
    guard let draft else {
      if let readError {
        return [
          failedSection(readError, detail: nil) { [weak self] in
            self?.read()
            self?.refresh()
          }
        ]
      }
      read()
      return [Section(rows: [.spinner(String(localized: "bots.tools.reading", defaultValue: "Reading tool details…"))])]
    }
    let editable = !saving && route.online
    let urlLabel = String(localized: "bots.tools.urlMode", defaultValue: "Connect to a URL")
    let commandLabel = String(localized: "bots.tools.commandMode", defaultValue: "Run a command")
    let nameLabel = String(localized: "bots.tools.serverName", defaultValue: "Server name")
    var first: [Row] = [
      .menu(
        title: String(localized: "bots.tools.serverType", defaultValue: "Server type"), value: draft.isURL ? urlLabel : commandLabel,
        options: [
          Option(title: urlLabel, selected: draft.isURL) { [weak self] in self?.change { $0.isURL = true } },
          Option(title: commandLabel, selected: !draft.isURL) { [weak self] in self?.change { $0.isURL = false } },
        ], enabled: editable),
      .value(title: nameLabel, value: draft.name, navigates: true, enabled: editable) { [weak self] in self?.editName(nameLabel) },
    ]
    if draft.isURL {
      let label = String(localized: "bots.tools.url", defaultValue: "Server URL")
      decor[IndexPath(row: first.count, section: firstSection)] = Decor(code: true)
      first.append(
        .value(title: label, subtitle: draft.url, navigates: true, enabled: editable) { [weak self] in
          self?.editText(
            label, draft.url, placeholder: String(localized: "bots.tools.urlPlaceholder", defaultValue: "https://example.com/mcp"),
            url: true
          ) { $0.url = $1 }
        })
    } else {
      let label = String(localized: "bots.tools.executable", defaultValue: "Executable")
      first.append(
        .value(title: label, value: draft.command, navigates: true, enabled: editable) { [weak self] in
          self?.editText(
            label, draft.command, placeholder: String(localized: "bots.tools.commandPlaceholder", defaultValue: "npx"), url: false
          ) { $0.command = $1 }
        })
    }
    var sections = [Section(rows: first)]
    if !draft.isURL {
      sections.append(
        Section(
          header: String(localized: "bots.tools.args", defaultValue: "Arguments"),
          rows: draft.args.enumerated().map { index, arg in
            .value(
              title: arg.isEmpty ? String(localized: "bots.tools.emptyArgument", defaultValue: "Empty") : arg, navigates: true,
              enabled: editable
            ) { [weak self] in self?.editArgument(index) }
          } + [
            .value(icon: .plus, title: String(localized: "bots.tools.addArg", defaultValue: "Add argument"), enabled: editable) {
              [weak self] in self?.editArgument(nil)
            }
          ]))
    }
    let isURL = draft.isURL
    sections.append(
      Section(
        header: isURL
          ? String(localized: "bots.tools.headers", defaultValue: "Headers")
          : String(localized: "bots.tools.env", defaultValue: "Environment variables"),
        rows: draft.secrets.map { row in
          .value(
            title: row.key,
            value: row.value.isEmpty
              ? String(localized: "bots.tools.valueSaved", defaultValue: "Saved")
              : String(localized: "bots.tools.valueNew", defaultValue: "New value"), navigates: true, enabled: editable
          ) { [weak self] in self?.editSecret(row) }
        } + [
          .value(
            icon: .plus,
            title: isURL
              ? String(localized: "bots.tools.addHeader", defaultValue: "Add header")
              : String(localized: "bots.tools.addVariable", defaultValue: "Add variable"), enabled: editable
          ) { [weak self] in self?.editSecret(nil) }
        ]))
    if let wrong = error ?? problem.map(ToolText.problem) {
      sections.append(Section(rows: [.status(icon: .triangleAlert, color: Palette.statusRed, title: wrong, detail: nil)]))
    } else if !isURL {
      sections[sections.count - 1].footer = String(localized: "bots.tools.trust", defaultValue: "Only add software you trust.")
    }
    return sections
  }

  private func change(_ edit: (inout ToolDraft) -> Void) {
    guard var next = draft else { return }
    edit(&next)
    draft = next
    error = nil
    refresh()
  }

  private func editName(_ label: String) {
    let taken = route.tools.tools?.taken(besides: name) ?? []
    push(
      ToolValueViewController(
        title: label, initial: [draft?.name ?? ""], fields: { _ in [.init(label: label, required: true, limit: 64)] },
        problem: { values in
          let next = values[0].trimmingCharacters(in: .whitespacesAndNewlines)
          guard taken.contains(next) else { return nil }
          let free = ToolNaming.free(next, taken: taken)
          return .init(
            text: String(
              localized: "bots.tools.nameTaken", defaultValue: "A tool named \(next) already exists. Choose another name."),
            fix: (String(localized: "bots.tools.useName", defaultValue: "Use \(free)"), [free]))
        }
      ) { [weak self] values in self?.change { $0.name = values[0].trimmingCharacters(in: .whitespacesAndNewlines) } })
  }

  private func editText(_ label: String, _ text: String, placeholder: String, url: Bool, set: @escaping (inout ToolDraft, String) -> Void) {
    push(
      ToolValueViewController(title: label, initial: [text], fields: { _ in [.init(label: label, placeholder: placeholder, url: url)] }) {
        [weak self] values in self?.change { set(&$0, values[0]) }
      })
  }

  private func editArgument(_ index: Int?) {
    let label = String(localized: "bots.tools.argument", defaultValue: "Argument")
    push(
      ToolValueViewController(
        title: label, initial: [index.flatMap { draft?.args[$0] } ?? ""], fields: { _ in [.init(label: label)] },
        remove: index.map { index in
          (String(localized: "bots.tools.removeArgument", defaultValue: "Remove argument"), { [weak self] in
            self?.change { $0.args.remove(at: index) }
          })
        }
      ) { [weak self] values in
        self?.change { if let index { $0.args[index] = values[0] } else { $0.args.append(values[0]) } }
      })
  }

  private func editSecret(_ row: ToolDraft.Secret?) {
    let header = draft?.isURL == true
    push(
      ToolValueViewController(
        title: header
          ? String(localized: "bots.tools.header", defaultValue: "Header") : String(localized: "bots.tools.variable", defaultValue: "Variable"),
        initial: [row?.key ?? "", row?.value ?? ""],
        fields: { values in
          // The saved value stays only under its saved name; any other name needs a new value.
          let keeps = row?.keepsSaved(as: values[0].trimmingCharacters(in: .whitespacesAndNewlines), header: header) == true
          return [
            .init(label: String(localized: "bots.tools.keyPlaceholder", defaultValue: "Name"), required: true, limit: 256),
            .init(
              label: String(localized: "bots.tools.valuePlaceholder", defaultValue: "Value"),
              placeholder: keeps
                ? String(localized: "bots.tools.savedPlaceholder", defaultValue: "Saved value · enter to replace") : nil,
              secret: true, required: !keeps, limit: 4096),
          ]
        },
        remove: row.map { row in
          (
            header
              ? String(localized: "bots.tools.removeHeaderRow", defaultValue: "Remove header")
              : String(localized: "bots.tools.removeVariableRow", defaultValue: "Remove variable"),
            { [weak self] in self?.change { $0.secrets.removeAll { $0.id == row.id } } }
          )
        }
      ) { [weak self] values in
        let next = ToolDraft.Secret(
          id: row?.id ?? UUID(), key: values[0].trimmingCharacters(in: .whitespacesAndNewlines), value: values[1], savedKey: row?.savedKey)
        self?.change {
          if let index = $0.secrets.firstIndex(where: { $0.id == next.id }) { $0.secrets[index] = next } else { $0.secrets.append(next) }
        }
      })
  }

  @objc private func saveDraft() {
    guard let draft, let saved, problem == nil, !saving, route.online else { return }
    saving = true
    error = nil
    refresh()
    Task {
      do {
        let tool = try await session.api.updateBotTool(botId: route.botId, name: name, version: saved.version, config: draft.json)
        await route.tools.reread(recheck: true)
        let done = onSaved
        dismiss(animated: true) { done(tool) }
      } catch {
        saving = false
        self.error = ToolText.error(error, session: session)
        refresh()
      }
    }
  }
}
