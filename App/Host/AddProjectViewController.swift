import OrcaCore
import UIKit

/// Add project (project-admission/AddProjectChoices.tsx): a folder already on the computer, a clone, or a new
/// repository there. Pages push inside the sheet it was opened from.
final class AddProjectViewController: UITableViewController {
  enum Choice: CaseIterable {
    case folder, clone, create

    var title: String {
      switch self {
      case .folder: String(localized: "projectAdmission.openFolder", defaultValue: "Open folder")
      case .clone: String(localized: "projectAdmission.cloneFromUrl", defaultValue: "Clone from URL")
      case .create: String(localized: "projectAdmission.newRepository", defaultValue: "New repository")
      }
    }

    var icon: Lucide {
      switch self {
      case .folder: .folderOpen
      case .clone: .gitBranch
      case .create: .folderPlus
      }
    }

    /// The page for this choice, a clone's URL filled in when known; `onAdded` gets the project if the page is still
    /// showing when it lands.
    @MainActor
    func page(session: HostSession, cloneURL: String = "", onAdded: @escaping (Repo) -> Void) -> UIViewController {
      switch self {
      case .folder: AddFolderViewController(session: session, onAdded: onAdded)
      case .clone: CloneProjectViewController(session: session, url: cloneURL, onAdded: onAdded)
      case .create: CreateProjectViewController(session: session, onAdded: onAdded)
      }
    }
  }

  private let session: HostSession
  private let onAdded: (Repo) -> Void

  init(session: HostSession, onAdded: @escaping (Repo) -> Void) {
    self.session = session
    self.onAdded = onAdded
    super.init(style: .insetGrouped)
    title = String(localized: "projectAdmission.addProject", defaultValue: "Add project")
    navigationItem.subtitle = Self.onHost(session)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  static func isOffered(by session: HostSession) -> Bool {
    session.status?.supports(ProjectAdmissionCapability.admit) == true
  }

  static func onHost(_ session: HostSession) -> String {
    String(format: String(localized: "hostFolders.onHost", defaultValue: "On %1$@"), session.name)
  }

  static func reason(_ error: Error) -> String { (error as? RPCError)?.message ?? error.localizedDescription }

  override func viewDidLoad() {
    super.viewDidLoad()
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "choice")
  }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { Choice.allCases.count }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "choice", for: indexPath)
    let choice = Choice.allCases[indexPath.row]
    var content = UIListContentConfiguration.cell()
    content.text = choice.title
    content.image = choice.icon.image(size: 18)
    content.imageProperties.tintColor = Palette.textSecondary
    content.imageProperties.reservedLayoutSize = CGSize(width: 22, height: 22)
    cell.contentConfiguration = content
    cell.accessoryType = .disclosureIndicator
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    navigationController?.pushViewController(
      Choice.allCases[indexPath.row].page(session: session, onAdded: onAdded), animated: true)
  }
}

/// A computer's folders, walked in place (host-folders/HostFolderBrowserPage.tsx), with one button to take the
/// folder showing.
class HostFolderViewController: UITableViewController {
  let session: HostSession
  private let startPath: String?
  private let marksGitRepos: Bool
  private(set) var directory: HostDirectory?
  private var home: String?
  private var opening: String?
  private var failure: (path: String?, message: String)?
  private let pick = UIBarButtonItem()

  var isPicking = false {
    didSet {
      navigationController?.isModalInPresentation = isPicking
      navigationItem.hidesBackButton = isPicking
      render()
    }
  }

  init(session: HostSession, startPath: String? = nil, marksGitRepos: Bool = false) {
    self.session = session
    self.startPath = startPath
    self.marksGitRepos = marksGitRepos
    super.init(style: .insetGrouped)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// What the button says for the folder showing.
  func pickTitle(_ directory: HostDirectory) -> String {
    String(localized: "hostFolders.selectFolder", defaultValue: "Select folder")
  }

  func picked(_ directory: HostDirectory) {}

  override func viewDidLoad() {
    super.viewDidLoad()
    navigationItem.subtitle = AddProjectViewController.onHost(session)
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "folder")
    pick.primaryAction = UIAction { [weak self] _ in
      guard let self, let directory = self.directory else { return }
      self.picked(directory)
    }
    pick.style = .prominent
    toolbarItems = [.flexibleSpace(), pick, .flexibleSpace()]
    render()
    load()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    navigationController?.setToolbarHidden(false, animated: animated)
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    navigationController?.setToolbarHidden(true, animated: animated)
  }

  private func load() {
    let api = session.api
    let marks = marksGitRepos
    Task { [weak self, startPath] in
      do {
        let home = try await api.browseDirectory("~", markGitRepos: marks)
        var first = home
        if let startPath, let start = try? await api.browseDirectory(startPath, markGitRepos: marks) { first = start }
        self?.home = home.path
        self?.directory = first
      } catch {
        self?.failure = (nil, AddProjectViewController.reason(error))
      }
      self?.render()
    }
  }

  private func open(_ path: String) {
    guard opening == nil, !isPicking else { return }
    opening = path
    render()
    let api = session.api
    let marks = marksGitRepos
    Task { [weak self] in
      do {
        let next = try await api.browseDirectory(path, markGitRepos: marks)
        self?.directory = next
        self?.tableView.setContentOffset(CGPoint(x: 0, y: -(self?.tableView.adjustedContentInset.top ?? 0)), animated: false)
      } catch {
        self?.failure = (path, AddProjectViewController.reason(error))
      }
      self?.opening = nil
      self?.render()
    }
  }

  private var isDriveList: Bool { directory.map { HostPath.isDriveList($0.path, isWindows: $0.windows) } ?? false }

  private var rows: [String?] {
    guard let directory, failure == nil else { return [] }
    let up: [String?] = HostPath.parent(directory.path, isWindows: directory.windows) == nil ? [] : [nil]
    return up + directory.folders
  }

  private func render() {
    title =
      directory.map {
        if isDriveList { return String(localized: "hostFolders.computer", defaultValue: "Computer") }
        return $0.path == home ? "~" : HostPath.name($0.path, isWindows: $0.windows)
      } ?? String(localized: "hostFolders.chooseFolderTitle", defaultValue: "Choose a folder")
    pick.title =
      directory.map { isDriveList ? String(localized: "hostFolders.chooseADrive", defaultValue: "Choose a drive") : pickTitle($0) } ?? ""
    pick.isEnabled = directory != nil && !isDriveList && failure == nil && opening == nil && !isPicking
    pick.isHidden = directory == nil
    if let failure {
      var content = UIContentUnavailableConfiguration.empty()
      content.secondaryText = failure.message
      content.button = .glass()
      content.button.title = String(localized: "common.retry", defaultValue: "Retry")
      content.buttonProperties.primaryAction = UIAction { [weak self] _ in
        self?.failure = nil
        if let path = failure.path { self?.open(path) } else { self?.load() }
        self?.render()
      }
      contentUnavailableConfiguration = content
    } else if directory == nil {
      var content = UIContentUnavailableConfiguration.loading()
      content.text = String(localized: "hostFolders.loadingFolders", defaultValue: "Loading folders…")
      contentUnavailableConfiguration = content
    } else {
      contentUnavailableConfiguration = nil
    }
    tableView.reloadData()
  }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

  override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
    directory?.folders.isEmpty == true && failure == nil ? String(localized: "hostFolders.noFolders", defaultValue: "No folders") : nil
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: "folder", for: indexPath)
    let name = rows[indexPath.row]
    var content = UIListContentConfiguration.cell()
    content.text = name ?? String(localized: "hostFolders.enclosingFolder", defaultValue: "Enclosing folder")
    let icon: Lucide = name == nil ? .arrowUp : directory?.gitFolders.contains(name ?? "") == true ? .folderGit2 : .folder
    content.image = icon.image(size: 18)
    content.imageProperties.tintColor = Palette.textSecondary
    content.imageProperties.reservedLayoutSize = CGSize(width: 22, height: 22)
    cell.contentConfiguration = content
    cell.accessoryType = name == nil ? .none : .disclosureIndicator
    cell.accessoryView = nil
    if let opening, path(for: name) == opening {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      cell.accessoryView = spinner
    }
    return cell
  }

  private func path(for name: String?) -> String? {
    guard let directory else { return nil }
    guard let name else { return HostPath.parent(directory.path, isWindows: directory.windows) }
    return HostPath.child(name, of: directory.path, isWindows: directory.windows)
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    if let path = path(for: rows[indexPath.row]) { open(path) }
  }
}

/// Open folder: a Git checkout is added as a project, any other folder as a plain one.
private final class AddFolderViewController: HostFolderViewController {
  private let onAdded: (Repo) -> Void

  init(session: HostSession, onAdded: @escaping (Repo) -> Void) {
    self.onAdded = onAdded
    super.init(session: session, marksGitRepos: true)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func pickTitle(_ directory: HostDirectory) -> String {
    let name = HostPath.name(directory.path, isWindows: directory.windows)
    let short = name.count > 24 ? "\(name.prefix(12))…\(name.suffix(10))" : name
    return String(
      format: directory.isGitRepo
        ? String(localized: "projectAdmission.addRepo", defaultValue: "Add “%1$@”")
        : String(localized: "projectAdmission.addAsFolder", defaultValue: "Add “%1$@” as a folder"), short)
  }

  override func picked(_ directory: HostDirectory) {
    isPicking = true
    let session = session
    Task { [weak self] in
      do {
        let repo = try await session.api.addProject(path: directory.path, isGit: directory.isGitRepo)
        session.adopt(repo)
        self?.isPicking = false
        self?.onAdded(repo)
      } catch {
        self?.isPicking = false
        let alert = UIAlertController(title: nil, message: AddProjectViewController.reason(error), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "common.ok", defaultValue: "OK"), style: .default))
        self?.present(alert, animated: true)
      }
    }
  }
}

/// Into / In: where a clone or a new repository goes.
private final class ParentFolderViewController: HostFolderViewController {
  private let onPick: (String) -> Void

  init(session: HostSession, startPath: String?, onPick: @escaping (String) -> Void) {
    self.onPick = onPick
    super.init(session: session, startPath: startPath)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func picked(_ directory: HostDirectory) {
    Haptics.select()
    onPick(directory.path)
    navigationController?.popViewController(animated: true)
  }
}

/// A short form: text fields, then a row with the parent folder, and one line under them.
private class ProjectFormViewController: UITableViewController {
  struct Field {
    var placeholder: String
    var text = ""
    var isURL = false
    var limit: Int
  }

  let session: HostSession
  let onAdded: (Repo) -> Void
  var fields: [Field]
  var places: HostPlaces?
  var parentPath: String?
  var placesError: String?
  private let parentTitle: String
  private var loadingPlaces = false

  init(session: HostSession, fields: [Field], parentTitle: String, onAdded: @escaping (Repo) -> Void) {
    self.session = session
    self.fields = fields
    self.parentTitle = parentTitle
    self.onAdded = onAdded
    super.init(style: .insetGrouped)
    navigationItem.subtitle = AddProjectViewController.onHost(session)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func changed() {}
  func submit() {}
  var showsForm: Bool { true }
  var note: (text: String, isError: Bool)? { nil }
  /// Shown for the parent folder's chevron while something is being checked.
  var isChecking: Bool { false }

  override func viewDidLoad() {
    super.viewDidLoad()
    tableView.register(ProjectFieldCell.self, forCellReuseIdentifier: "field")
    tableView.register(UITableViewCell.self, forCellReuseIdentifier: "parent")
    tableView.keyboardDismissMode = .interactive
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    if parentPath == nil { loadPlaces() }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    if showsForm, fields[0].text.isEmpty {
      (tableView.cellForRow(at: IndexPath(row: 0, section: 0)) as? ProjectFieldCell)?.field.becomeFirstResponder()
    }
  }

  private func loadPlaces() {
    guard !loadingPlaces else { return }
    loadingPlaces = true
    placesError = nil
    let api = session.api
    Task { [weak self] in
      do {
        let places = try await api.hostPlaces()
        self?.places = places
        self?.parentPath = self?.parentPath ?? places.defaultParent
      } catch {
        self?.placesError = AddProjectViewController.reason(error)
      }
      self?.loadingPlaces = false
      self?.changed()
      self?.updateRest()
    }
  }

  /// Redraws all but the fields, which may be being typed in.
  func updateRest() {
    guard isViewLoaded, showsForm, tableView.numberOfSections > 0 else { return }
    let row = IndexPath(row: fields.count, section: 0)
    if let cell = tableView.cellForRow(at: row) { configureParent(cell) }
    for index in fields.indices {
      (tableView.cellForRow(at: IndexPath(row: index, section: 0)) as? ProjectFieldCell)?.field.placeholder = fields[index].placeholder
    }
    if let footer = tableView.footerView(forSection: 0) { configureFooter(footer) }
    tableView.performBatchUpdates(nil)
  }

  private func configureParent(_ cell: UITableViewCell) {
    var content = UIListContentConfiguration.valueCell()
    content.text = parentTitle
    content.secondaryText = parentPath.map { places?.shown($0) ?? $0 }
    content.secondaryTextProperties.color = Palette.textSecondary
    content.secondaryTextProperties.lineBreakMode = .byTruncatingMiddle
    cell.contentConfiguration = content
    cell.isUserInteractionEnabled = parentPath != nil
    cell.accessoryType = .disclosureIndicator
    cell.accessoryView = nil
    if isChecking || (parentPath == nil && placesError == nil) {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      cell.accessoryView = spinner
    }
  }

  private func configureFooter(_ footer: UITableViewHeaderFooterView) {
    var content = UIListContentConfiguration.groupedFooter()
    let note = placesError.map { ($0, true) } ?? note
    // A line's room is kept, so the form doesn't jump as notes come and go.
    content.text = note?.0 ?? " "
    if note?.1 == true { content.textProperties.color = Palette.statusRed }
    footer.contentConfiguration = content
  }

  override func numberOfSections(in tableView: UITableView) -> Int { showsForm ? 1 : 0 }
  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { fields.count + 1 }

  override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
    let footer = UITableViewHeaderFooterView(reuseIdentifier: nil)
    configureFooter(footer)
    return footer
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    guard indexPath.row < fields.count else {
      let cell = tableView.dequeueReusableCell(withIdentifier: "parent", for: indexPath)
      configureParent(cell)
      return cell
    }
    let cell = tableView.dequeueReusableCell(withIdentifier: "field", for: indexPath) as! ProjectFieldCell
    let index = indexPath.row
    let isLast = index == fields.count - 1
    cell.show(fields[index], returnKey: isLast ? .done : .next) { [weak self] text in
      self?.fields[index].text = text
      self?.changed()
    } onReturn: { [weak self] in
      if isLast {
        self?.submit()
      } else {
        (self?.tableView.cellForRow(at: IndexPath(row: index + 1, section: 0)) as? ProjectFieldCell)?.field.becomeFirstResponder()
      }
    }
    return cell
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    guard indexPath.row == fields.count, parentPath != nil else { return }
    view.endEditing(true)
    navigationController?.pushViewController(
      ParentFolderViewController(session: session, startPath: parentPath) { [weak self] path in
        self?.parentPath = path
        self?.changed()
        self?.updateRest()
      }, animated: true)
  }
}

private final class ProjectFieldCell: UITableViewCell, UITextFieldDelegate {
  let field = UITextField()
  private var limit = 0
  private var onChange: ((String) -> Void)?
  private var onReturn: (() -> Void)?

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    selectionStyle = .none
    field.textColor = Palette.textPrimary
    field.autocapitalizationType = .none
    field.autocorrectionType = .no
    field.spellCheckingType = .no
    field.clearButtonMode = .whileEditing
    field.delegate = self
    field.addAction(UIAction { [weak self] _ in self?.onChange?(self?.field.text ?? "") }, for: .editingChanged)
    field.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(field)
    NSLayoutConstraint.activate([
      field.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
      field.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      field.topAnchor.constraint(equalTo: contentView.topAnchor),
      field.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(
    _ value: ProjectFormViewController.Field, returnKey: UIReturnKeyType, onChange: @escaping (String) -> Void,
    onReturn: @escaping () -> Void
  ) {
    field.text = value.text
    field.placeholder = value.placeholder
    field.font = value.isURL ? Typography.mono(15) : Typography.font(16)
    field.keyboardType = value.isURL ? .URL : .default
    field.returnKeyType = returnKey
    field.accessibilityLabel =
      value.isURL
      ? String(localized: "projectAdmission.repositoryUrl", defaultValue: "Repository URL")
      : String(localized: "projectAdmission.name", defaultValue: "Name")
    limit = value.limit
    self.onChange = onChange
    self.onReturn = onReturn
  }

  func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
    string.isEmpty || (textField.text ?? "").utf16.count - range.length + string.utf16.count <= limit
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    onReturn?()
    return false
  }
}

/// New repository: a name and where it goes.
private final class CreateProjectViewController: ProjectFormViewController {
  private var creating = false
  private var errorText: String?
  private lazy var create = UIBarButtonItem(
    title: String(localized: "projectAdmission.create", defaultValue: "Create"),
    primaryAction: UIAction { [weak self] _ in self?.submit() })

  init(session: HostSession, onAdded: @escaping (Repo) -> Void) {
    super.init(
      session: session, fields: [.init(placeholder: String(localized: "projectAdmission.name", defaultValue: "Name"), limit: 255)],
      parentTitle: String(localized: "projectAdmission.in", defaultValue: "In"), onAdded: onAdded)
    title = String(localized: "projectAdmission.newRepository", defaultValue: "New repository")
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var name: String { fields[0].text.trimmingCharacters(in: .whitespacesAndNewlines) }

  override var note: (text: String, isError: Bool)? {
    if let errorText { return (errorText, true) }
    guard !name.isEmpty, let parentPath, let places else { return nil }
    return (
      String(
        format: String(localized: "projectAdmission.createsWithGit", defaultValue: "Creates %1$@ with Git."),
        places.shown(places.path(name, in: parentPath))), false
    )
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    create.style = .prominent
    navigationItem.rightBarButtonItem = create
    updateRest()
  }

  override func changed() {
    errorText = nil
    updateRest()
  }

  override func updateRest() {
    create.isEnabled = !creating && !name.isEmpty && parentPath != nil
    super.updateRest()
  }

  override func submit() {
    guard !creating, !name.isEmpty, let parentPath else { return }
    creating = true
    errorText = nil
    navigationItem.hidesBackButton = true
    navigationController?.isModalInPresentation = true
    let spinner = UIActivityIndicatorView(style: .medium)
    spinner.startAnimating()
    navigationItem.rightBarButtonItem = UIBarButtonItem(customView: spinner)
    updateRest()
    let session = session
    let name = name
    Task { [weak self] in
      do {
        let repo = try await session.api.createProject(name: name, in: parentPath)
        session.adopt(repo)
        self?.finish()
        self?.onAdded(repo)
      } catch {
        self?.errorText = AddProjectViewController.reason(error)
        self?.finish()
      }
    }
  }

  private func finish() {
    creating = false
    navigationItem.hidesBackButton = false
    navigationController?.isModalInPresentation = false
    navigationItem.rightBarButtonItem = create
    updateRest()
  }
}

/// Clone from URL. Going back leaves the clone running; its project is listed when it lands.
private final class CloneProjectViewController: ProjectFormViewController {
  /// Each host's clone, so coming back finds the one still running.
  private static var clones: [UUID: ProjectClone] = [:]

  private enum Check { case checking, done(CloneTargetCheck), failed(String) }
  private let clone: ProjectClone
  private var check: Check?
  private var checked: CloneTarget?
  private var checkTask: Task<Void, Never>?
  private var isAsking = false
  private var ticker: Task<Void, Never>?
  private var shownState = ProjectClone.State.idle
  private lazy var start = UIBarButtonItem(
    title: String(localized: "projectAdmission.clone", defaultValue: "Clone"),
    primaryAction: UIAction { [weak self] _ in self?.submit() })

  init(session: HostSession, url: String, onAdded: @escaping (Repo) -> Void) {
    let id = session.host.id
    clone = Self.clones[id] ?? ProjectClone()
    Self.clones[id] = clone
    super.init(
      session: session,
      fields: [
        .init(placeholder: "https://github.com/owner/repo", text: url, isURL: true, limit: 4096),
        .init(placeholder: String(localized: "projectAdmission.name", defaultValue: "Name"), limit: 255),
      ],
      parentTitle: String(localized: "projectAdmission.into", defaultValue: "Into"), onAdded: onAdded)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit {
    checkTask?.cancel()
    ticker?.cancel()
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    // A failure seen before isn't this opening's; one still running is.
    if !clone.isRunning { clone.dismiss() }
    start.style = .prominent
    clone.onLanded = { [weak self, session] repo in
      session.adopt(repo)
      guard let self, self.viewIfLoaded?.window != nil else { return }
      self.onAdded(repo)
    }
    renderClone()
  }

  override func updateProperties() {
    super.updateProperties()
    _ = (clone.state, clone.isCancelling, clone.cancelUnconfirmed)
    renderClone()
  }

  override var showsForm: Bool {
    switch clone.state {
    case .idle, .failed: true
    case .cloning, .lost: false
    }
  }

  override var isChecking: Bool { if case .checking = check { true } else { false } }

  /// What would be cloned, once there is enough to ask about.
  private var target: CloneTarget? {
    let url = fields[0].text.trimmingCharacters(in: .whitespacesAndNewlines)
    let name = fields[1].text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !url.isEmpty, let parentPath else { return nil }
    return CloneTarget(url: url, destination: parentPath, folderName: name.isEmpty ? nil : name)
  }

  override var note: (text: String, isError: Bool)? {
    if case .failed(let name, let message, let target) = clone.state {
      let line =
        GitAccess.isFailure(message)
        ? String(
          format: String(
            localized: "projectAdmission.cloneAccessFailed",
            defaultValue: "Couldn’t find this repository, or it’s private. Sign in to %1$@ on %2$@ and retry."),
          GitAccess.service(for: target.url), session.name)
        : String(format: String(localized: "projectAdmission.cloneFailedLine", defaultValue: "Couldn’t clone %1$@."), name)
      return (line + "\n\n" + message, true)
    }
    switch check {
    case .failed(let message): return (message, true)
    case .done(let result):
      guard let parentPath, let places else { return nil }
      let path = places.shown(places.path(result.folderName, in: parentPath))
      return result.isFree
        ? (String(format: String(localized: "projectAdmission.clonesTo", defaultValue: "Clones to %1$@"), path), false)
        : (
          String(
            format: String(localized: "projectAdmission.cloneTargetTaken", defaultValue: "%1$@ already exists. Change the name."), path),
          true
        )
    default: return nil
    }
  }

  override func changed() {
    if case .failed = clone.state { clone.dismiss() }
    checkTask?.cancel()
    guard let target else {
      check = nil
      checked = nil
      updateRest()
      return
    }
    guard target != checked else { return updateRest() }
    check = .checking
    checked = nil
    updateRest()
    checkTask = Task { [weak self] in
      guard (try? await Task.sleep(for: .milliseconds(400))) != nil else { return }
      self?.ask()
    }
  }

  /// One question at a time: the host can't stop one, so later edits wait for it and only the newest is asked.
  private func ask() {
    guard !isAsking, let target else { return }
    isAsking = true
    let api = session.api
    Task { [weak self] in
      let answer: Check
      do { answer = .done(try await api.checkCloneTarget(target)) } catch { answer = .failed(AddProjectViewController.reason(error)) }
      guard let self else { return }
      self.isAsking = false
      if self.target == target {
        self.check = answer
        self.checked = target
        if case .done(let result) = answer, target.folderName == nil { self.fields[1].placeholder = result.folderName }
        self.updateRest()
      } else if self.target != nil {
        self.ask()
      }
    }
  }

  override func updateRest() {
    var ready = false
    if case .failed = clone.state { ready = true }
    if case .done(let result) = check, result.isFree { ready = true }
    start.isEnabled = ready
    super.updateRest()
  }

  override func submit() {
    let cancels = session.status?.supports(ProjectAdmissionCapability.cancelClone) == true
    if case .failed(let name, _, let target) = clone.state {
      clone.start(target, name: name, api: session.api, cancellable: cancels)
    } else if case .done(let result) = check, result.isFree, let target {
      clone.start(target, name: result.folderName, api: session.api, cancellable: cancels && !result.isExistingFolder)
    } else {
      return
    }
    view.endEditing(true)
  }

  private func renderClone() {
    guard isViewLoaded else { return }
    let changed = shownState != clone.state
    shownState = clone.state
    ticker?.cancel()
    ticker = nil
    title = String(localized: "projectAdmission.cloneRepository", defaultValue: "Clone repository")
    navigationItem.rightBarButtonItem = showsForm ? start : nil
    switch clone.state {
    case .idle, .failed:
      contentUnavailableConfiguration = nil
    case .cloning(let name, let since):
      title = String(format: String(localized: "projectAdmission.cloningName", defaultValue: "Cloning %1$@"), name)
      showRunning(since: since)
      ticker = Task { [weak self] in
        while (try? await Task.sleep(for: .seconds(1))) != nil { self?.showRunning(since: since) }
      }
    case .lost(let name):
      var content = UIContentUnavailableConfiguration.empty()
      content.text = String(format: String(localized: "projectAdmission.cloneLost", defaultValue: "Lost touch with %1$@"), session.name)
      content.secondaryText = String(
        format: String(
          localized: "projectAdmission.cloneLostMessage",
          defaultValue: "It may still be cloning %1$@ there. It shows in your projects when it’s done."), name)
      content.button = .glass()
      content.button.title = String(localized: "common.close", defaultValue: "Close")
      content.buttonProperties.primaryAction = UIAction { [weak self] _ in
        self?.clone.dismiss()
        self?.navigationController?.popViewController(animated: true)
      }
      if clone.canCancel { addCancel(&content) }
      contentUnavailableConfiguration = content
    }
    if changed { tableView.reloadData() }
    updateRest()
  }

  private func showRunning(since: Date) {
    let seconds = max(0, Int(Date().timeIntervalSince(since)))
    let elapsed = "\(seconds / 60):" + String(format: "%02d", seconds % 60)
    var content = UIContentUnavailableConfiguration.loading()
    content.text = String(format: String(localized: "projectAdmission.cloningElapsed", defaultValue: "Cloning… %1$@"), elapsed)
    content.textProperties.numberOfLines = 0
    if clone.cancelUnconfirmed {
      content.secondaryText = String(
        localized: "projectAdmission.cancelCloneUnconfirmed",
        defaultValue: "Could not confirm cancellation. The clone may still be running.")
    }
    if clone.canCancel { addCancel(&content) }
    contentUnavailableConfiguration = content
  }

  private func addCancel(_ content: inout UIContentUnavailableConfiguration) {
    var button = UIButton.Configuration.plain()
    button.title = String(localized: "projectAdmission.cancelClone", defaultValue: "Cancel clone")
    button.showsActivityIndicator = clone.isCancelling
    content.secondaryButton = button
    content.secondaryButtonProperties.isEnabled = !clone.isCancelling
    content.secondaryButtonProperties.primaryAction = UIAction { [weak self] _ in
      guard let self else { return }
      Task { await self.clone.cancel(api: self.session.api) }
    }
  }
}
