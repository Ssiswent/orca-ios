import OrcaCore
import UIKit

/// Add an MCP server: Custom server on top, then the apps, with search and a category filter
/// (mcp-servers/MobileMcpAddSheet.tsx). An app already on the host opens its page.
final class McpAddViewController: McpPageController, UISearchResultsUpdating {
  private let onOpen: (McpServer) -> Void
  private var filter: McpCatalogEntry.Category?
  private var adding: String?
  private var error: String?
  private let search = UISearchController(searchResultsController: nil)
  private lazy var filterItem = UIBarButtonItem(image: Lucide.slidersHorizontal.image(size: 20), menu: nil)

  init(model: McpServersModel, onOpen: @escaping (McpServer) -> Void) {
    self.onOpen = onOpen
    super.init(model: model)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// `onOpen` runs with the one server added or picked, once the sheet has gone.
  static func sheet(model: McpServersModel, onOpen: @escaping (McpServer) -> Void) -> UIViewController {
    UINavigationController(rootViewController: McpAddViewController(model: model, onOpen: onOpen))
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "mcpServers.addTitle", defaultValue: "Add an MCP server")
    navigationItem.subtitle = session.name
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    navigationItem.rightBarButtonItem = filterItem
    search.searchResultsUpdater = self
    search.obscuresBackgroundDuringPresentation = false
    search.searchBar.placeholder = String(localized: "mcpServers.searchApps", defaultValue: "Search apps")
    navigationItem.searchController = search
    navigationItem.hidesSearchBarWhenScrolling = false
    definesPresentationContext = true
    tableView.keyboardDismissMode = .onDrag
  }

  func updateSearchResults(for searchController: UISearchController) { refresh() }

  private static func name(_ category: McpCatalogEntry.Category) -> String {
    switch category {
    case .coding: String(localized: "mcpServers.category.coding", defaultValue: "Coding")
    case .chat: String(localized: "mcpServers.category.chat", defaultValue: "Chat")
    case .monitoring: String(localized: "mcpServers.category.monitoring", defaultValue: "Monitoring")
    case .docs: String(localized: "mcpServers.category.docs", defaultValue: "Docs and projects")
    case .more: String(localized: "mcpServers.category.more", defaultValue: "More")
    }
  }

  private func showFilter() {
    filterItem.isSelected = filter != nil
    filterItem.accessibilityLabel =
      filter.map { String(localized: "mcpServers.filterActive", defaultValue: "Filter, \(Self.name($0))") }
      ?? String(localized: "mcpServers.filter", defaultValue: "Filter")
    let categories = McpCatalogEntry.Category.allCases.filter { category in McpCatalogEntry.all.contains { $0.category == category } }
    filterItem.menu = UIMenu(
      options: .singleSelection,
      children: ([nil] + categories).map { category in
        UIAction(
          title: category.map(Self.name) ?? String(localized: "mcpServers.allApps", defaultValue: "All apps"),
          state: filter == category ? .on : .off
        ) { [weak self] _ in
          self?.filter = category
          self?.refresh()
        }
      })
  }

  private func onHost(_ entry: McpCatalogEntry) -> McpServer? { model.list?.servers.first { $0.catalogEntry?.id == entry.id } }

  override func build() -> [Section] {
    showFilter()
    let query = (search.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    var sections = [
      Section(rows: [
        .value(
          icon: .plus, title: String(localized: "mcpServers.customServer", defaultValue: "Custom server"),
          subtitle: String(localized: "mcpServers.customServerLine", defaultValue: "URL, command or pasted config"), navigates: true,
          enabled: model.online && adding == nil
        ) { [weak self] in self?.custom(nil) }
      ])
    ]
    let shown = McpCatalogEntry.Category.allCases.flatMap { category in McpCatalogEntry.all.filter { $0.category == category } }.filter {
      (filter == nil || $0.category == filter)
        && (query.isEmpty || "\($0.name) \(ToolText.line(ofApp: $0.id) ?? "")".localizedCaseInsensitiveContains(query))
    }
    guard !shown.isEmpty else {
      return sections + [
        Section(rows: [.custom(noteCell(String(localized: "mcpServers.noMatch", defaultValue: "No app matches “\(query)”.")))])
      ]
    }
    let section = firstSection + 1
    if let error { sections.append(Section(rows: [.status(icon: .triangleAlert, color: Palette.statusRed, title: error, detail: nil)])) }
    sections.append(
      Section(
        header: String(localized: "mcpServers.apps", defaultValue: "Apps"),
        rows: shown.enumerated().map { index, entry in
          let added = onHost(entry) != nil
          var decor = Decor(image: McpText.mark(entry, isCommand: false))
          if adding == entry.id {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            decor.accessory = spinner
          }
          self.decor[IndexPath(row: index, section: section + (error == nil ? 0 : 1))] = decor
          return .value(
            title: entry.name, value: added ? String(localized: "mcpServers.added", defaultValue: "Added") : nil,
            subtitle: ToolText.line(ofApp: entry.id) ?? "", navigates: true, enabled: model.online || added
          ) { [weak self] in self?.pick(entry) }
        }))
    return sections
  }

  private func finish(_ server: McpServer) {
    let done = onOpen
    // Search owns a presentation of its own.
    search.isActive = false
    (navigationController ?? self).dismiss(animated: true) { done(server) }
  }

  private func pick(_ entry: McpCatalogEntry) {
    // One add at a time: its answer opens its page.
    guard adding == nil else { return }
    if let added = onHost(entry) { return finish(added) }
    // A token to paste, or a site to pick: Custom server shows them before Add.
    if !entry.headers.isEmpty || entry.app.blank != nil { return custom(entry) }
    adding = entry.id
    error = nil
    refresh()
    Task {
      do {
        let added = try await model.api.addMcpServer(source: entry.app.address(), name: entry.id)
        model.apply(added)
        if let server = added.first, viewIfLoaded?.window != nil { finish(server) }
      } catch {
        self.error = ToolText.error(error, session: session)
      }
      adding = nil
      refresh()
    }
  }

  private func custom(_ preset: McpCatalogEntry?) {
    push(
      McpCustomServerViewController(model: model, preset: preset) { [weak self] added in
        guard let self else { return }
        if added.count == 1 { return self.finish(added[0]) }
        self.search.isActive = false
        (self.navigationController ?? self).dismiss(animated: true) {
          Toast.shared.show(String(localized: "mcpServers.addedMany", defaultValue: "Added \(added.count) servers"))
        }
      })
  }
}

/// One field takes a URL, a start command, an mcpServers block or `mcp add` lines, and the host reads it
/// (mcp-servers/MobileMcpCustomServerPage.tsx). A plain URL can carry headers.
final class McpCustomServerViewController: McpPageController {
  private let preset: McpCatalogEntry?
  private let presetSource: String
  private let onAdded: ([McpServer]) -> Void
  private let field = GrowingTextCell(
    placeholder: String(localized: "mcpServers.sourcePlaceholder", defaultValue: "https://… or npx …"),
    label: String(localized: "mcpServers.sourceLabel", defaultValue: "Server URL or start command"))
  private var headers: [McpHeadersViewController.Header]
  private var preview: (source: String, servers: [McpPastePreview])?
  private var previewing: Task<Void, Never>?
  private var saving = false
  private var error: String?
  private var shownState: [AnyHashable] = []

  init(model: McpServersModel, preset: McpCatalogEntry?, onAdded: @escaping ([McpServer]) -> Void) {
    self.preset = preset
    presetSource = preset?.app.address() ?? ""
    self.onAdded = onAdded
    headers = preset?.headers.map { .init(key: $0.key, value: "", prefix: $0.prefix) } ?? []
    super.init(model: model)
    field.text = presetSource
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "mcpServers.customServer", defaultValue: "Custom server")
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      title: String(localized: "mcpServers.addButton", defaultValue: "Add"), style: .prominent, target: self, action: #selector(addServer))
    field.onChange = { [weak self] in
      self?.error = nil
      self?.typedChanged()
    }
    field.onResize = { [weak self] in self?.tableView.performBatchUpdates(nil) }
    typedChanged()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if preset == nil { field.field.becomeFirstResponder() }
  }

  private var typed: String { field.text.trimmingCharacters(in: .whitespacesAndNewlines) }
  /// Headers go with a plain URL; a pasted block carries its own.
  private var isURL: Bool { typed.wholeMatch(of: /https?:\/\/\S+/.ignoresCase()) != nil }
  private var found: [McpPastePreview] { preview.flatMap { $0.source == typed ? $0.servers : nil } ?? [] }
  private var missing: McpHeadersViewController.Header? { isURL ? headers.first(where: \.isEmpty) : nil }

  private var name: String {
    let taken = Set((model.list?.servers ?? []).map(\.name))
    if let preset { return ToolNaming.free(preset.id, taken: taken) }
    if found.count == 1 { return found[0].name }
    return isURL ? ToolNaming.free(ToolNaming.name(from: typed), taken: taken) : ""
  }

  private func typedChanged() {
    previewing?.cancel()
    let source = typed
    if !source.isEmpty {
      previewing = Task {
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        // A paste it can't read previews as nothing; Add then says why.
        let servers = (try? await model.api.previewMcpPaste(source)) ?? []
        guard !Task.isCancelled else { return }
        preview = (source, servers)
        refresh()
      }
    }
    refresh()
  }

  override func refresh() {
    navigationItem.rightBarButtonItem?.isEnabled = !typed.isEmpty && model.online && !saving && missing == nil
    navigationItem.hidesBackButton = saving
    navigationController?.isModalInPresentation = saving
    field.field.isEditable = !saving
    let state: [AnyHashable] = [
      typed.isEmpty, isURL, name, found.map(\.name), found.first?.isCommand, headers.map(\.key), missing?.key, error, saving, model.online,
    ]
    // Rows change only with what they say, so typing keeps its keyboard.
    guard sections.isEmpty || state != shownState else { return }
    shownState = state
    let focused = field.field.isFirstResponder
    super.refresh()
    if focused, !saving { field.field.becomeFirstResponder() }
  }

  override func build() -> [Section] {
    var sections = [
      Section(
        header: String(localized: "mcpServers.sourceLabel", defaultValue: "Server URL or start command"),
        footer: String(
          localized: "mcpServers.sourceNote", defaultValue: "Paste a server URL, a start command or an mcpServers config."),
        rows: [.custom(field)])
    ]
    if let error { sections.append(Section(rows: [.status(icon: .triangleAlert, color: Palette.statusRed, title: error, detail: nil)])) }
    guard !found.isEmpty || isURL else { return sections }
    var rows: [Row] = []
    if found.count > 1 {
      decor[IndexPath(row: 0, section: firstSection + sections.count)] = Decor(lines: 3)
      rows.append(
        .value(
          title: String(localized: "mcpServers.servers", defaultValue: "Servers"), subtitle: found.map(\.name).joined(separator: ", ")))
    } else {
      rows += [
        .value(
          title: String(localized: "mcpServers.serverType", defaultValue: "Server type"),
          value: found.first?.isCommand == true
            ? String(localized: "mcpServers.commandMode", defaultValue: "Run a command")
            : String(localized: "mcpServers.urlMode", defaultValue: "Connect to a URL")),
        .value(title: String(localized: "mcpServers.serverName", defaultValue: "Server name"), value: name),
      ]
    }
    if isURL {
      rows.append(
        .value(
          title: String(localized: "mcpServers.headers", defaultValue: "Headers"),
          value: headers.isEmpty
            ? String(localized: "mcpServers.headersNone", defaultValue: "None") : headers.map(\.key).joined(separator: ", "),
          navigates: true, enabled: !saving
        ) { [weak self] in
          guard let self else { return }
          self.push(
            McpHeadersViewController(headers: self.headers) { [weak self] in
              self?.headers = $0
              self?.refresh()
            })
        })
    }
    sections.append(
      Section(
        header: String(localized: "mcpServers.details", defaultValue: "Details"),
        footer: missing.map {
          String(localized: "mcpServers.headerMissing", defaultValue: "Fill in \($0.key) to add this server.")
        } ?? String(localized: "mcpServers.trust", defaultValue: "Only add software you trust."), rows: rows))
    return sections
  }

  @objc private func addServer() {
    guard !typed.isEmpty, !saving, model.online, missing == nil else { return }
    saving = true
    error = nil
    let source = typed
    let name = name
    // Only the app's own address takes its scheme for a bare token.
    let sent =
      isURL
      ? headers.map { (key: $0.key, value: McpCatalogEntry.filled($0.value, prefix: source == presetSource ? $0.prefix : nil)) } : []
    refresh()
    Task {
      do {
        let added =
          sent.isEmpty
          ? try await model.api.addMcpServer(source: source, name: preset == nil ? nil : name)
          : try await model.api.addMcpServer(name: name, url: source, headers: sent)
        model.apply(added)
        onAdded(added)
      } catch {
        saving = false
        self.error = ToolText.error(error, session: session)
        refresh()
      }
    }
  }
}

/// A server's headers, one page per header; their values stay hidden once typed.
class McpHeadersViewController: SettingsPageViewController {
  struct Header: Equatable {
    var key: String
    var value: String
    /// What goes before a bare token.
    var prefix: String?
    var isEmpty: Bool { value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  }

  private(set) var headers: [Header]
  private let onChange: ([Header]) -> Void
  /// The prefix a name takes, from the catalog.
  var prefix: (String) -> String? = { _ in nil }
  /// Checks names and values before Done, as a saved server's do.
  var strict = false
  var locked = false { didSet { show() } }

  init(headers: [Header], onChange: @escaping ([Header]) -> Void) {
    self.headers = headers
    self.onChange = onChange
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "mcpServers.headers", defaultValue: "Headers")
    show()
  }

  func footer() -> String? { nil }

  func show() {
    guard isViewLoaded else { return }
    sections = [
      Section(
        footer: footer(),
        rows: headers.enumerated().map { index, header in
          .value(
            title: header.key, value: header.isEmpty ? String(localized: "mcpServers.headerEmpty", defaultValue: "Empty") : "••••••",
            subtitle: header.isEmpty
              ? header.prefix.map {
                String(
                  localized: "mcpServers.headerPrefixHint",
                  defaultValue: "Paste your token (\($0.trimmingCharacters(in: .whitespaces)) is added automatically)")
              } : nil, navigates: true, enabled: !locked
          ) { [weak self] in self?.edit(index) }
        }
          + (headers.count < 64
            ? [
              .value(icon: .plus, title: String(localized: "mcpServers.addHeader", defaultValue: "Add header"), enabled: !locked) {
                [weak self] in self?.edit(nil)
              }
            ] : []))
    ]
  }

  private func edit(_ index: Int?) {
    let row = index.map { headers[$0] }
    let others = headers.enumerated().filter { $0.offset != index }.map { $0.element.key.lowercased() }
    let prefix = prefix
    func prefixOf(_ key: String) -> String? {
      prefix(key) ?? (key.trimmingCharacters(in: .whitespaces) == row?.key ? row?.prefix : nil)
    }
    navigationController?.pushViewController(
      ToolValueViewController(
        title: String(localized: "mcpServers.header", defaultValue: "Header"), initial: [row?.key ?? "", row?.value ?? ""],
        fields: { values in
          [
            .init(label: String(localized: "mcpServers.headerName", defaultValue: "Name"), required: true, limit: 256),
            .init(
              label: String(localized: "mcpServers.headerValue", defaultValue: "Value"),
              placeholder: prefixOf(values[0]).map {
                String(
                  localized: "mcpServers.headerTokenPlaceholder",
                  defaultValue: "Paste token (\($0.trimmingCharacters(in: .whitespaces)) added)")
              }, secret: true, required: true, limit: 4096),
          ]
        },
        problem: { [strict] values in
          let key = values[0].trimmingCharacters(in: .whitespacesAndNewlines)
          guard strict, !key.isEmpty else { return nil }
          if others.contains(key.lowercased()) { return .init(text: ToolText.problem(.namesRepeat)) }
          return ToolDraft.isHeaderName(key) && !values[1].contains(where: { "\r\n\0".contains($0) })
            ? nil : .init(text: ToolText.problem(.rowInvalid))
        },
        remove: index.map { index in
          (
            String(localized: "mcpServers.removeHeader", defaultValue: "Remove header"),
            { [weak self] in self?.change { $0.remove(at: index) } }
          )
        }
      ) { [weak self] values in
        let key = values[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let next = Header(key: key, value: values[1], prefix: prefixOf(key))
        self?.change { if let index { $0[index] = next } else { $0.append(next) } }
      }, animated: true)
  }

  private func change(_ edit: (inout [Header]) -> Void) {
    edit(&headers)
    onChange(headers)
    show()
  }
}

/// Entering a saved server's headers again, all of them, or one environment value
/// (mcp-servers/MobileMcpSecretSheet.tsx).
final class McpSecretsViewController: McpHeadersViewController {
  private let server: McpServer
  private let details: ToolDetails
  private let onSave: (JSONValue) async -> Bool

  private init(server: McpServer, details: ToolDetails, saved: [ToolDetails.Secret], onSave: @escaping (JSONValue) async -> Bool) {
    self.server = server
    self.details = details
    self.onSave = onSave
    let entry = server.catalogEntry
    let keys = saved.isEmpty ? entry?.headers.map(\.key) ?? [] : saved.map(\.key)
    super.init(headers: keys.map { Header(key: $0, value: "", prefix: entry?.prefix(of: $0)) }) { _ in }
    prefix = { entry?.prefix(of: $0) }
    strict = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  static func sheet(server: McpServer, details: ToolDetails, onSave: @escaping (JSONValue) async -> Bool) -> UIViewController {
    let page: UIViewController
    switch details.server {
    case .url(_, let headers): page = McpSecretsViewController(server: server, details: details, saved: headers, onSave: onSave)
    case .command(_, _, let env):
      let value = ToolValueViewController(
        title: String(localized: "mcpServers.envVar", defaultValue: "Environment variable"), initial: [env.first?.key ?? "", ""],
        fields: { _ in
          [
            .init(label: String(localized: "mcpServers.envName", defaultValue: "Name"), required: true, limit: 256),
            .init(label: String(localized: "mcpServers.envValue", defaultValue: "Value"), secret: true, required: true, limit: 4096),
          ]
        }
      ) { _ in }
      value.onSave = { values in
        await onSave(details.reentering([(values[0].trimmingCharacters(in: .whitespacesAndNewlines), values[1])], of: server))
      }
      page = value
    }
    let navigation = UINavigationController(rootViewController: page)
    navigation.isModalInPresentation = true
    page.navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .cancel, primaryAction: UIAction { [weak page] _ in page?.dismiss(animated: true) })
    return navigation
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      title: String(localized: "common.save", defaultValue: "Save"), style: .prominent, target: self, action: #selector(saveHeaders))
    show()
  }

  override func footer() -> String? {
    String(
      localized: "mcpServers.reenterHeadersNote",
      defaultValue: "Saving replaces all saved headers for this server. Enter every header it requires before saving.")
  }

  override func show() {
    super.show()
    navigationItem.rightBarButtonItem?.isEnabled = !locked && !headers.isEmpty && !headers.contains(where: \.isEmpty)
    navigationItem.leftBarButtonItem?.isEnabled = !locked
  }

  @objc private func saveHeaders() {
    locked = true
    Task {
      if await onSave(details.reentering(headers.map { ($0.key, $0.value) }, of: server)) {
        dismiss(animated: true)
      } else {
        locked = false
      }
    }
  }
}

/// A text field that grows with its lines, as a row the page keeps.
final class GrowingTextCell: UITableViewCell, UITextViewDelegate {
  let field = UITextView()
  var onChange: () -> Void = {}
  /// The text took more or fewer lines.
  var onResize: () -> Void = {}
  private let placeholder: TextLabel
  private var lastHeight: CGFloat = 0

  var text: String {
    get { field.text }
    set {
      field.text = newValue
      placeholder.isHidden = !newValue.isEmpty
    }
  }

  init(placeholder: String, label: String, code: Bool = true, lines: Int = 1) {
    self.placeholder = TextLabel(placeholder, size: 15, color: Palette.textMuted, lines: 0)
    super.init(style: .default, reuseIdentifier: nil)
    backgroundColor = Palette.bgRaised
    selectionStyle = .none
    let font = code ? UIFont.monospacedSystemFont(ofSize: 15, weight: .regular) : .systemFont(ofSize: 16)
    field.font = font
    field.textColor = Palette.textPrimary
    field.backgroundColor = .clear
    field.isScrollEnabled = false
    field.textContainerInset = UIEdgeInsets(top: 13, left: 12, bottom: 13, right: 12)
    field.accessibilityLabel = label
    field.delegate = self
    if code {
      field.autocapitalizationType = .none
      field.autocorrectionType = .no
      field.spellCheckingType = .no
      field.smartQuotesType = .no
      field.smartDashesType = .no
    }
    contentView.addSubview(field)
    field.pin(to: contentView)
    self.placeholder.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(self.placeholder)
    NSLayoutConstraint.activate([
      field.heightAnchor.constraint(greaterThanOrEqualToConstant: font.lineHeight * CGFloat(lines) + 26),
      self.placeholder.topAnchor.constraint(equalTo: field.topAnchor, constant: 13),
      self.placeholder.leadingAnchor.constraint(equalTo: field.leadingAnchor, constant: 17),
      self.placeholder.trailingAnchor.constraint(equalTo: field.trailingAnchor, constant: -17),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func textViewDidChange(_ textView: UITextView) {
    placeholder.isHidden = !textView.text.isEmpty
    let height = textView.sizeThatFits(CGSize(width: textView.bounds.width, height: .greatestFiniteMagnitude)).height
    if height != lastHeight {
      lastHeight = height
      onResize()
    }
    onChange()
  }
}
